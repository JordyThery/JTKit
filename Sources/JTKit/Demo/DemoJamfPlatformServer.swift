import Foundation
import os

/// The situations a demo can show besides the normal one, chosen with the
/// launch argument `-JTKitDemoScenario <name>` (for tests).
public nonisolated enum DemoScenario: String, Sendable, CaseIterable {
    /// A Jamf School environment: the device-group list answers 404
    /// `TENANT_NOT_FOUND`, and Blueprints are scoped to numeric group IDs.
    case jamfSchool
    /// Jamf Pro, Jamf School, Intune and Apple Business or Apple School Manager refuse
    /// device reads and commands with 403, as when the API client or app
    /// registration lacks the permission.
    case missingPermission
    /// Every service answers its first request after sign-in with 429 Too
    /// Many Requests and `Retry-After: 1`, then as usual: the “blocked,
    /// waiting” an app shows while a service limits it.
    case rateLimited
}

/// Another server’s answers, with its first request after sign-in refused
/// with 429 and `Retry-After` (`DemoScenario.rateLimited`).
public nonisolated final class DemoRateLimitedServer: DemoServer, Sendable {
    private let server: any DemoServer
    private let retryAfter: Int
    // state behind one lock
    private struct State {
        var limitedOnce = false
        var limitedCountValue = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// How many requests were answered with 429.
    public var limitedCount: Int { state.withLock { $0.limitedCountValue } }

    public init(_ server: any DemoServer, retryAfter: Int = 1) {
        self.server = server
        self.retryAfter = max(retryAfter, 0)
    }

    public func respond(to request: DemoRequest) -> DemoResponse {
        let isSignIn = Self.isSignIn(request)
        let limits = state.withLock { state in
            guard !isSignIn, !state.limitedOnce else { return false }
            state.limitedOnce = true
            state.limitedCountValue += 1
            return true
        }
        guard limits else { return server.respond(to: request) }
        return DemoResponse(status: 429, headers: ["Content-Type": "application/json", "Retry-After": "\(retryAfter)"],
                            body: Data(#"{"httpStatus":429,"errors":[{"code":"TOO_MANY_REQUESTS","description":"Too many requests. Try again later."}]}"#.utf8))
    }

    /// Token requests: Jamf’s `auth/token` and `oauth/token`, Microsoft’s and Apple’s OAuth endpoints.
    static func isSignIn(_ request: DemoRequest) -> Bool {
        let path = request.pathSegments.map { $0.lowercased() }
        return path.last == "token" || path.contains("oauth2") || path.contains("oauth")
    }
}

/// An in-memory Jamf Platform API: sign-in, device groups, environments and
/// Blueprints (list, detail, create, merge-patch, deploy, report). It answers
/// what JTKit’s client sends, with the behavior seen on the real service:
///
/// - on create and patch, `com.jamf.ddm-configuration-profile` payloads are
///   stored the way the service stores them (payload UUID = identifier, a few
///   keys added or dropped); Wi-Fi without `SetupModes` is refused;
/// - a patch replaces whole values (JSON merge-patch, arrays wholesale);
/// - patching `steps` of a Blueprint without a scope fails with 400 NotBlank
///   `scopeId`; a scope-only patch works;
/// - a Blueprint assigned to a division can’t be patched (409
///   `DIVISION_PATCH_NOT_ALLOWED`);
/// - changing a deployed Blueprint makes it Out of Date;
/// - a Wi-Fi payload’s `Password`, and `UserName`, `UserPassword` and
///   `OuterIdentity` in its `EAPClientConfiguration`, are read back as ten
///   asterisks (2.2.0). The mask is accepted back in a payload with the same
///   `payloadIdentifier` that holds the value, and the stored value is kept;
///   anywhere else, and in a new Blueprint, it’s refused with 400
///   `VALIDATION_FAILURE`. Leaving the key out deletes the stored value;
/// - a deployment moves `PENDING → DEPLOYING → SUCCEEDED` over successive reads.
///
/// Every request but the sign-in needs a token the sign-in gave out, as on
/// the gateway. Errors come in the gateway’s shape, so JTKit reads them as
/// from a tenant.
/// An app can add its own device groups (`add(groups:)`) and its own services
/// under a path (`route(_:to:)`), e.g. Classic API profiles behind the gateway.
/// Given a Jamf Pro object store (`jamfPro`), the gateway’s `/pro/…` and
/// `/proclassic/…` are answered from it; an app’s own route comes first.
public nonisolated final class DemoJamfPlatformServer: DemoServer, Sendable {
    private struct Stored {
        var blueprint: LosslessJSON.Object
        var pollsSinceDeploy: Int?
    }

    // state behind one lock
    private struct State {
        var blueprints: [String: Stored] = [:]
        /// The order Blueprints came in, for equal creation dates.
        var order: [String] = []
        var lastStarted = Date.distantPast
        var createCountValue = 0
        var deployCountValue = 0
        var patchCountValue = 0
        var tokenCount = 0
        var tokens: Set<String> = []
        var requestCountValue = 0
        var groups: [JamfPlatform.DeviceGroup]
        /// An app’s own services under a path of this server (`route(_:to:)`).
        var routes: [(path: [String], server: any DemoServer)] = []
        var unreachable = false
    }

    private let state: OSAllocatedUnfairLock<State>
    private let scenario: DemoScenario?
    /// The Jamf Pro behind the gateway: `/pro/…` is its Jamf Pro API,
    /// `/proclassic/…` its Classic API.
    public let jamfPro: DemoJamfProObjects?
    private let pollsToSucceed: Int
    private let failDeployments: Bool
    /// The environment the server answers for: its ID and organization name.
    private let environmentID: String
    private let organizationName: String?

    public var createCount: Int { state.withLock { $0.createCountValue } }
    public var deployCount: Int { state.withLock { $0.deployCountValue } }
    public var patchCount: Int { state.withLock { $0.patchCountValue } }
    /// Every request answered, sign-ins included.
    public var requestCount: Int { state.withLock { $0.requestCountValue } }

    /// While on, the server can’t be reached: every request, the sign-in
    /// included, fails without an answer (`DemoResponse.unreachable`), as for
    /// a server that is down or a host that doesn’t resolve. Off by default;
    /// the app can switch it while it runs (1.16.0).
    public var isUnreachable: Bool {
        get { state.withLock { $0.unreachable } }
        set { state.withLock { $0.unreachable = newValue } }
    }

    /// - Parameters:
    ///   - groups: the device groups; Contoso’s by default.
    ///   - blueprints: the Blueprints to start with, oldest first; Contoso’s by default.
    ///   - scenario: e.g. `.jamfSchool`.
    ///   - pollsToSucceed: reads of a deploying Blueprint before it reports success.
    ///   - failDeployments: deployments end as failed instead.
    ///   - jamfPro: the Jamf Pro behind the gateway (`/pro/…`, `/proclassic/…`); none by default.
    ///   - environmentID, organizationName: the environment it lists; Contoso’s by default (1.16.0).
    public init(
        groups: [JamfPlatform.DeviceGroup]? = nil,
        blueprints: [LosslessJSON.Object]? = nil,
        scenario: DemoScenario? = nil,
        pollsToSucceed: Int = 3,
        failDeployments: Bool = false,
        jamfPro: DemoJamfProObjects? = nil,
        environmentID: String = DemoSamples.platformEnvironmentID,
        organizationName: String? = nil
    ) {
        self.scenario = scenario
        self.jamfPro = jamfPro
        self.environmentID = environmentID
        self.organizationName = organizationName
        var state = State(groups: scenario == .jamfSchool ? [] : (groups ?? DemoSamples.platformGroups))
        self.pollsToSucceed = pollsToSucceed
        self.failDeployments = failDeployments
        for blueprint in blueprints ?? DemoSamples.platformBlueprints(jamfSchool: scenario == .jamfSchool) {
            guard let id = blueprint["id"]?.stringValue else { continue }
            state.blueprints[id] = Stored(blueprint: blueprint)
            state.order.append(id)
        }
        self.state = OSAllocatedUnfairLock(initialState: state)
    }

    /// Adds an empty, undeployed Blueprint, e.g. a same-named one for a duplicate check.
    @discardableResult
    public func seed(name: String) -> String {
        let id = UUID().uuidString.lowercased()
        state.withLock { state in
            state.blueprints[id] = Stored(blueprint: Self.blueprint(
                id: id, name: name, description: nil, deviceGroups: [], created: Self.now(), updated: nil,
                state: "NOT_DEPLOYED", steps: []))
            state.order.append(id)
        }
        return id
    }

    /// Adds Blueprints, e.g. an app’s own sample data, after the ones already
    /// there. They’re stored the way the service stores them, as on create
    /// (`com.jamf.ddm-configuration-profile` payloads included), so they read
    /// back as from a tenant and an unchanged payload stays unchanged when
    /// patched. One whose ID is already there replaces it in place; one
    /// without an ID is skipped.
    public func add(_ blueprints: [LosslessJSON.Object]) {
        state.withLock { state in
            for var blueprint in blueprints {
                guard let id = blueprint["id"]?.stringValue else { continue }
                if let steps = blueprint["steps"]?.arrayValue {
                    blueprint["steps"] = .array(Self.storedSteps(steps))
                }
                if state.blueprints[id] == nil { state.order.append(id) }
                state.blueprints[id] = Stored(blueprint: blueprint)
            }
        }
    }

    /// A Blueprint as the server holds it now, or nil: stored secrets unmasked, unlike a read.
    public func blueprint(id: String) -> LosslessJSON.Object? {
        state.withLock { $0.blueprints[id]?.blueprint }
    }

    /// Adds device groups, e.g. an app’s own sample groups, after the ones
    /// already there. One whose ID is already there replaces it in place.
    public func add(groups newGroups: [JamfPlatform.DeviceGroup]) {
        state.withLock { state in
            for group in newGroups {
                if let index = state.groups.firstIndex(where: { $0.id == group.id }) {
                    state.groups[index] = group
                } else {
                    state.groups.append(group)
                }
            }
        }
    }

    /// Hands every request whose path starts with `path` (e.g. `"proclassic"`)
    /// to `server`, an app’s own fake service behind this one, so the app’s
    /// requests there run through JTKit’s real client like the rest. Sign-in
    /// stays this server’s. The longest matching path wins; a path given
    /// again replaces its server.
    public func route(_ path: String, to server: any DemoServer) {
        let segments = path.split(separator: "/").map(String.init)
        guard !segments.isEmpty else { return }
        state.withLock { state in
            state.routes.removeAll { $0.path == segments }
            state.routes.append((segments, server))
            state.routes.sort { $0.path.count > $1.path.count }
        }
    }

    // MARK: Requests

    public func respond(to request: DemoRequest) -> DemoResponse {
        if isUnreachable { return .unreachable }
        let parts = request.pathSegments
        let method = request.method
        let isSignIn = method == "POST" && parts == ["auth", "token"]
        let signedIn = DemoJSON.bearer(request).map { token in state.withLock { $0.tokens.contains(token) } } ?? false
        guard isSignIn || signedIn else {
            state.withLock { $0.requestCountValue += 1 }
            return Self.error(401, "INVALID_TOKEN", "Unauthorized")
        }
        let routed: (any DemoServer)? = state.withLock { state in
            state.routes.first { parts.starts(with: $0.path) }?.server
        }
        if let routed {
            state.withLock { $0.requestCountValue += 1 }
            // Outside the lock: the app’s server may take its time or ask this one.
            return routed.respond(to: request)
        }
        if let jamfPro, let first = parts.first, first == "pro" || first == "proclassic", parts.count > 1 {
            state.withLock { $0.requestCountValue += 1 }
            // as the gateway does: the Jamf Pro API under /pro, the Classic API under /proclassic
            return jamfPro.respond(to: request, parts: [first == "pro" ? "api" : "JSSResource"] + parts.dropFirst())
        }
        return state.withLock { state in
            state.requestCountValue += 1
            if isSignIn {
                state.tokenCount += 1
                state.tokens.insert("demo-token-\(state.tokenCount)")
                return .json(200, .object(LosslessJSON.Object([
                    "access_token": .string("demo-token-\(state.tokenCount)"),
                    "token_type": .string("Bearer"),
                    "expires_in": .number(.init(1799)),
                ])))
            }
            if method == "GET", parts == ["device-groups", "v1", "device-groups"] {
                if scenario == .jamfSchool {
                    return Self.error(404, "TENANT_NOT_FOUND", "Tenant not found")
                }
                return groupPage(state, query: request.query)
            }
            if method == "GET", parts == ["organization", "v1", "environments"] {
                return .json(200, .object(LosslessJSON.Object(["results": .array([.object(LosslessJSON.Object([
                    "id": .string(environmentID),
                    "name": .string(organizationName
                        ?? (scenario == .jamfSchool ? DemoSamples.schoolOrganization : DemoSamples.organization)),
                ]))])])))
            }
            guard parts.count >= 3, Array(parts[0...2]) == ["blueprints", "v1", "blueprints"] else {
                return Self.error(404, "NOT_FOUND", "No such resource in demo mode.")
            }
            switch (method, parts.count) {
            case ("GET", 3):
                return list(state, query: request.query)
            case ("POST", 3):
                return create(&state, request.body)
            case ("GET", 4):
                return detail(&state, id: parts[3])
            case ("PATCH", 4):
                return patch(&state, id: parts[3], body: request.body)
            case ("POST", 5) where parts[4] == "deploy":
                return deploy(&state, id: parts[3])
            case ("GET", 5) where parts[4] == "report":
                return report(state, id: parts[3])
            default:
                return Self.error(404, "NOT_FOUND", "No such resource in demo mode.")
            }
        }
    }

    private func groupPage(_ state: State, query: [String: String]) -> DemoResponse {
        let items: [LosslessJSON] = state.groups.map { group in
            var object = LosslessJSON.Object([
                "id": .string(group.id),
                "name": .string(group.name),
                "description": group.description.map(LosslessJSON.string) ?? .null,
                "deviceType": .string(Self.raw(group.deviceType)),
                "groupType": .string(Self.raw(group.groupType)),
            ])
            if let count = group.memberCount { object["memberCount"] = .number(.init(count)) }
            return .object(object)
        }
        return Self.page(items, query: query)
    }

    private func list(_ state: State, query: [String: String]) -> DemoResponse {
        let search = query["search"] ?? ""
        // By creation date (ISO 8601 sorts as text), then by the order they came in.
        var ids = state.order.enumerated().sorted { first, second in
            let a = state.blueprints[first.element]?.blueprint["created"]?.stringValue ?? ""
            let b = state.blueprints[second.element]?.blueprint["created"]?.stringValue ?? ""
            return a == b ? first.offset < second.offset : a < b
        }.map(\.element)
        if (query["sort"] ?? "created:desc").hasSuffix(":desc") { ids.reverse() }
        let overviews: [LosslessJSON] = ids.compactMap { state.blueprints[$0]?.blueprint }
            .filter { search.isEmpty || ($0["name"]?.stringValue?.localizedCaseInsensitiveContains(search) ?? false) }
            .map { blueprint in
                var overview = blueprint
                overview["steps"] = nil
                return .object(overview)
            }
        return Self.page(overviews, query: query)
    }

    private func create(_ state: inout State, _ data: Data) -> DemoResponse {
        guard let request = try? LosslessJSON(data: data) else {
            return Self.error(400, "INVALID_FIELD", "The body is not valid JSON.")
        }
        let groups = request["scope"]?["deviceGroups"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard !groups.isEmpty else {
            return Self.error(400, "INVALID_FIELD", "must not be empty", field: "scope.deviceGroups")
        }
        let steps = request["steps"]?.arrayValue ?? []
        if let refusal = Self.checkWiFi(steps) { return refusal }
        if let masked = JamfPlatform.MaskedValues.locations(inSteps: .array(steps)).first {
            return Self.maskRefused(masked)
        }
        state.createCountValue += 1
        let id = UUID().uuidString.lowercased()
        let now = Self.now()
        state.blueprints[id] = Stored(blueprint: Self.blueprint(
            id: id, name: request["name"]?.stringValue ?? "", description: request["description"]?.stringValue,
            deviceGroups: groups, created: now, updated: now, state: "NOT_DEPLOYED", steps: Self.storedSteps(steps)))
        state.order.append(id)
        return .json(201, .object(LosslessJSON.Object([
            "id": .string(id),
            "href": .string("/blueprints/v1/blueprints/\(id)"),
        ])))
    }

    private func detail(_ state: inout State, id: String) -> DemoResponse {
        guard var stored = state.blueprints[id] else { return Self.notFound() }
        if let polls = stored.pollsSinceDeploy {
            let next = polls + 1
            let started = stored.blueprint["deploymentState"]?["lastDeployment"]?["started"]?.stringValue ?? Self.now()
            if next >= pollsToSucceed {
                stored.pollsSinceDeploy = nil
                if failDeployments {
                    Self.setDeployment(&stored.blueprint, state: "NOT_DEPLOYED", started: started, job: "FAILED")
                } else {
                    Self.setDeployment(&stored.blueprint, state: "DEPLOYED", started: started, job: "SUCCEEDED")
                }
            } else {
                stored.pollsSinceDeploy = next
                let state = stored.blueprint["deploymentState"]?["state"]?.stringValue ?? "NOT_DEPLOYED"
                Self.setDeployment(&stored.blueprint, state: state, started: started, job: next == 1 ? "PENDING" : "DEPLOYING")
            }
            state.blueprints[id] = stored
        }
        return .json(200, .object(Self.masked(stored.blueprint)))
    }

    private func patch(_ state: inout State, id: String, body: Data) -> DemoResponse {
        guard var stored = state.blueprints[id] else { return Self.notFound() }
        guard let request = (try? LosslessJSON(data: body))?.objectValue else {
            return Self.error(400, "INVALID_FIELD", "The body is not valid JSON.")
        }
        if let division = stored.blueprint["divisionId"], division != .null {
            return Self.error(409, "DIVISION_PATCH_NOT_ALLOWED", "Blueprints assigned to a division can’t be changed through the API.")
        }
        let scope = request["scope"] ?? stored.blueprint["scope"]
        let groups = scope?["deviceGroups"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if request["steps"] != nil, groups.isEmpty {
            return Self.error(400, "NotBlank", "must not be blank", field: "scopeId")
        }
        if request["scope"] != nil, groups.isEmpty {
            return Self.error(400, "INVALID_FIELD", "must not be empty", field: "scope.deviceGroups")
        }
        if let steps = request["steps"] {
            guard let array = steps.arrayValue else {
                return Self.error(400, "INVALID_FIELD", "must be an array", field: "steps")
            }
            if let refusal = Self.checkWiFi(array) { return refusal }
            let restored: [LosslessJSON]
            switch Self.restoringMasks(array, from: stored.blueprint["steps"]) {
            case .success(let steps): restored = steps
            case .failure(let refusal): return refusal.response
            }
            stored.blueprint["steps"] = .array(Self.storedSteps(restored))
        }
        for key in ["name", "description", "scope"] {
            if let value = request[key] { stored.blueprint[key] = value }
        }
        state.patchCountValue += 1
        stored.blueprint["updated"] = .string(Self.now())
        // Any change to a deployed Blueprint leaves the devices behind until it’s deployed again.
        if stored.blueprint["deploymentState"]?["state"]?.stringValue == "DEPLOYED",
           request["steps"] != nil || request["scope"] != nil {
            var deployment = stored.blueprint["deploymentState"]?.objectValue ?? LosslessJSON.Object()
            deployment["state"] = .string("OUT_OF_DATE")
            stored.blueprint["deploymentState"] = .object(deployment)
        }
        state.blueprints[id] = stored
        return DemoResponse(status: 204)
    }

    private func deploy(_ state: inout State, id: String) -> DemoResponse {
        guard var stored = state.blueprints[id] else { return Self.notFound() }
        guard !(stored.blueprint["steps"]?.arrayValue ?? []).isEmpty else {
            return Self.error(409, "NOT_VALID_FOR_DEPLOYMENT", "Blueprint has no steps")
        }
        state.deployCountValue += 1
        stored.pollsSinceDeploy = 0
        // Each deployment gets its own start time, so a watch can tell it from the previous one.
        let started = max(Date(), state.lastStarted.addingTimeInterval(0.001))
        state.lastStarted = started
        let current = stored.blueprint["deploymentState"]?["state"]?.stringValue ?? "NOT_DEPLOYED"
        Self.setDeployment(&stored.blueprint, state: current,
                           started: started.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)),
                           job: "PENDING")
        state.blueprints[id] = stored
        return DemoResponse(status: 202)
    }

    private func report(_ state: State, id: String) -> DemoResponse {
        guard let stored = state.blueprints[id] else { return Self.notFound() }
        let sizes = Dictionary(state.groups.map { ($0.id, $0.memberCount ?? 0) }, uniquingKeysWith: { first, _ in first })
        let scope = stored.blueprint["scope"]?["deviceGroups"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let devices = scope.reduce(0) { $0 + (sizes[$1] ?? 3) }
        let deployment = stored.blueprint["deploymentState"]
        let deployed = deployment?["state"]?.stringValue == "DEPLOYED"
            && (deployment?["lastDeployment"]?["state"]?.stringValue ?? "SUCCEEDED") == "SUCCEEDED"
        let succeeded = deployed ? devices : 0
        return .json(200, .object(LosslessJSON.Object([
            "succeeded": .number(.init(succeeded)),
            "failed": .number(.init(0)),
            "pending": .number(.init(devices - succeeded)),
        ])))
    }

    // MARK: Building answers

    private static func page(_ items: [LosslessJSON], query: [String: String]) -> DemoResponse {
        let page = max(query["page"].flatMap(Int.init) ?? 0, 0)
        let size = max(query["page-size"].flatMap(Int.init) ?? 100, 1)
        let slice = items.dropFirst(page * size).prefix(size)
        return .json(200, .object(LosslessJSON.Object([
            "totalCount": .number(.init(items.count)),
            "hasNext": .bool((page + 1) * size < items.count),
            "results": .array(Array(slice)),
        ])))
    }

    /// Observed live: Wi-Fi SetupModes must not be empty.
    private static func checkWiFi(_ steps: [LosslessJSON]) -> DemoResponse? {
        for (stepIndex, step) in steps.enumerated() {
            for (componentIndex, component) in (step["components"]?.arrayValue ?? []).enumerated() {
                for (index, payload) in (component["configuration"]?["payloadContent"]?.arrayValue ?? []).enumerated()
                where payload["payloadType"]?.stringValue == "com.apple.wifi.managed" && payload["SetupModes"]?.arrayValue?.isEmpty == true {
                    return error(400, "SIZE", "size must be between 1 and 2147483647",
                                 field: "steps[\(stepIndex)].components[\(componentIndex)].configuration.payloadContent[\(index)].setupModes")
                }
            }
        }
        return nil
    }

    /// The keys the service reads back masked, by payload type.
    static let maskedKeys: [String: [[LosslessJSON.PathComponent]]] = [
        "com.apple.wifi.managed": [
            [.key("Password")],
            [.key("EAPClientConfiguration"), .key("UserName")],
            [.key("EAPClientConfiguration"), .key("UserPassword")],
            [.key("EAPClientConfiguration"), .key("OuterIdentity")],
        ],
    ]

    /// The mask the service answers with.
    static let mask = "**********"

    /// A Blueprint as read back: the stored secrets as the mask.
    private static func masked(_ blueprint: LosslessJSON.Object) -> LosslessJSON.Object {
        var json = LosslessJSON.object(blueprint)
        for (path, payload) in profilePayloads(json["steps"]) {
            for keyPath in maskedKeys[payload["payloadType"]?.stringValue ?? ""] ?? []
            where !(payload.value(at: keyPath)?.stringValue ?? "").isEmpty {
                json.setValue(.string(mask), at: [.key("steps")] + path + keyPath)
            }
        }
        return json.objectValue ?? blueprint
    }

    private struct Refusal: Error { let response: DemoResponse }

    /// `steps` with every mask replaced by the value stored in the payload
    /// with the same `payloadIdentifier`, or the refusal when there is none.
    private static func restoringMasks(_ steps: [LosslessJSON], from stored: LosslessJSON?) -> Result<[LosslessJSON], Refusal> {
        let storedPayloads = Dictionary(
            profilePayloads(stored).compactMap { _, payload in payload["payloadIdentifier"]?.stringValue.map { ($0, payload) } },
            uniquingKeysWith: { first, _ in first })
        var json = LosslessJSON.array(steps)
        for location in JamfPlatform.MaskedValues.locations(inSteps: json) {
            guard let identifier = location.payloadIdentifier,
                  let value = storedPayloads[identifier]?.value(at: location.keyPath)?.stringValue,
                  !value.isEmpty, !JamfPlatform.MaskedValues.isMask(value)
            else { return .failure(Refusal(response: maskRefused(location))) }
            json.setValue(.string(value), at: Array(location.path.dropFirst()))
        }
        return .success(json.arrayValue ?? steps)
    }

    /// Every configuration profile payload in `steps`, with its path from
    /// `steps` (`[i].components[j].configuration.payloadContent[k]`).
    private static func profilePayloads(_ steps: LosslessJSON?) -> [([LosslessJSON.PathComponent], LosslessJSON)] {
        (steps?.arrayValue ?? []).enumerated().flatMap { stepIndex, step in
            (step["components"]?.arrayValue ?? []).enumerated().flatMap { componentIndex, component in
                guard component["identifier"]?.stringValue == JamfPlatform.MaskedValues.profileComponent else {
                    return [([LosslessJSON.PathComponent], LosslessJSON)]()
                }
                return (component["configuration"]?["payloadContent"]?.arrayValue ?? []).enumerated().map { index, payload in
                    ([.index(stepIndex), .key("components"), .index(componentIndex),
                      .key("configuration"), .key("payloadContent"), .index(index)], payload)
                }
            }
        }
    }

    private static func maskRefused(_ location: JamfPlatform.MaskedValues.Location) -> DemoResponse {
        error(400, "VALIDATION_FAILURE", "Validation failed", field: location.path.pathString)
    }

    private static func storedSteps(_ steps: [LosslessJSON]) -> [LosslessJSON] {
        steps.map { step in
            guard var object = step.objectValue else { return step }
            object["components"] = .array((step["components"]?.arrayValue ?? []).map { component in
                guard var item = component.objectValue,
                      item["identifier"]?.stringValue == "com.jamf.ddm-configuration-profile",
                      let configuration = item["configuration"] else { return component }
                item["configuration"] = canonicalise(configuration)
                return .object(item)
            })
            return .object(object)
        }
    }

    private static func blueprint(
        id: String, name: String, description: String?, deviceGroups: [String], created: String, updated: String?,
        state: String, steps: [LosslessJSON]
    ) -> LosslessJSON.Object {
        LosslessJSON.Object([
            "id": .string(id),
            "name": .string(name),
            "description": description.map(LosslessJSON.string) ?? .null,
            "scope": .object(LosslessJSON.Object(["deviceGroups": .array(deviceGroups.map(LosslessJSON.string))])),
            "created": .string(created),
            "updated": updated.map(LosslessJSON.string) ?? .null,
            "deploymentState": .object(LosslessJSON.Object(["state": .string(state)])),
            "steps": .array(steps),
        ])
    }

    private static func setDeployment(_ blueprint: inout LosslessJSON.Object, state: String, started: String, job: String) {
        blueprint["deploymentState"] = .object(LosslessJSON.Object([
            "state": .string(state),
            "lastDeployment": .object(LosslessJSON.Object(["started": .string(started), "state": .string(job)])),
        ]))
    }

    /// The service’s storage of a `com.jamf.ddm-configuration-profile` configuration.
    private static func canonicalise(_ configuration: LosslessJSON) -> LosslessJSON {
        guard var object = configuration.objectValue else { return configuration }
        let payloads = object["payloadContent"]?.arrayValue ?? []
        object["payloadContent"] = .array(payloads.map { payload in
            guard var item = payload.objectValue else { return payload }
            // Observed live: these payload-level keys aren’t stored.
            item["PayloadDescription"] = nil
            item["PayloadEnabled"] = nil
            // Observed live: the API overwrites each payload’s UUID with its identifier.
            if let identifier = item["payloadIdentifier"] { item["payloadUUID"] = identifier }
            if item["payloadVersion"] == nil { item["payloadVersion"] = .number(.init(1)) }
            if item["payloadOrganization"] == nil { item["payloadOrganization"] = .string("Jamf") }
            if item["payloadDisplayName"] == nil {
                item["payloadDisplayName"] = .string(item["payloadType"]?.stringValue ?? "Payload")
            }
            return .object(item)
        })
        return .object(object)
    }

    /// An error in the gateway’s shape.
    private static func error(_ status: Int, _ code: String, _ description: String, field: String? = nil) -> DemoResponse {
        var item = LosslessJSON.Object(["code": .string(code)])
        if let field { item["field"] = .string(field) }
        item["description"] = .string(description)
        return .json(status, .object(LosslessJSON.Object([
            "httpStatus": .number(.init(status)),
            "traceId": .string("demo-trace"),
            "errors": .array([.object(item)]),
        ])))
    }

    private static func notFound() -> DemoResponse {
        error(404, "NOT_FOUND", "Blueprint doesn’t exist")
    }

    private static func raw(_ type: JamfPlatform.DeviceGroup.DeviceType) -> String {
        switch type {
        case .computer: "COMPUTER"
        case .mobile: "MOBILE"
        case let .other(raw): raw
        }
    }

    private static func raw(_ type: JamfPlatform.DeviceGroup.GroupType) -> String {
        switch type {
        case .smart: "SMART"
        case .static: "STATIC"
        case let .other(raw): raw
        }
    }

    private static func now() -> String {
        Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
    }
}
