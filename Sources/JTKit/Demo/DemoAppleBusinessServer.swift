import CryptoKit
import Foundation

/// Apple’s sign-in for Apple Business and Apple School Manager
/// (`account.apple.com`): it checks the signed client assertion against the
/// public key registered for the client ID, as Apple does, so JTKit’s real
/// sign-in code runs. Tokens carry their scope; the API servers accept only
/// their own.
public nonisolated final class DemoAppleSignInServer: DemoServer, @unchecked Sendable {
    public static let host = "account.apple.com"

    private let lock = NSLock()
    private let keys: [String: P256.Signing.PublicKey]
    private var count = 0

    /// - Parameter keys: by client ID, the public key of the private key that signs its assertions.
    public init(keys: [String: P256.Signing.PublicKey]) {
        self.keys = keys
    }

    public func respond(to request: DemoRequest) -> DemoResponse {
        lock.withLock {
            guard request.method == "POST", request.pathSegments == ["auth", "oauth2", "v2", "token"] else {
                return DemoJSON.response(404, ["error": "not_found"])
            }
            let form = DemoJSON.form(request.body)
            let clientID = form["client_id"] ?? ""
            guard form["grant_type"] == "client_credentials",
                  form["client_assertion_type"] == "urn:ietf:params:oauth:client-assertion-type:jwt-bearer",
                  let key = keys[clientID], Self.verify(form["client_assertion"] ?? "", clientID: clientID, key: key) else {
                return DemoJSON.response(400, ["error": "invalid_client", "error_description": "The client assertion is invalid. (demo mode)"])
            }
            let scope = form["scope"] ?? ""
            let expected = clientID.hasPrefix("SCHOOLAPI.") ? ABM.Service.school.scope : ABM.Service.business.scope
            guard scope == expected else {
                return DemoJSON.response(400, ["error": "invalid_scope", "error_description": "Unknown scope. (demo mode)"])
            }
            count += 1
            return DemoJSON.response(200, ["access_token": "demo-apple-\(scope)-\(count)", "token_type": "Bearer",
                                           "expires_in": 3600, "scope": scope])
        }
    }

    /// An ES256 JWT for this client, addressed to Apple’s sign-in, signed by `key`'s private key.
    static func verify(_ jwt: String, clientID: String, key: P256.Signing.PublicKey) -> Bool {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let header = decode(parts[0]).flatMap(DemoJSON.object), header["alg"] as? String == "ES256",
              let claims = decode(parts[1]).flatMap(DemoJSON.object),
              claims["iss"] as? String == clientID, claims["sub"] as? String == clientID,
              claims["aud"] as? String == ABM.TokenProvider.tokenURL.absoluteString,
              let raw = decode(parts[2]), let signature = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else {
            return false
        }
        return key.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8))
    }

    private static func decode(_ base64URL: String) -> Data? {
        var text = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        return Data(base64Encoded: text)
    }
}

/// One Apple Business or Apple School Manager organization of
/// `DemoWorld` (Contoso or Contoso Academy) on Apple’s own address: devices,
/// the organization read, MDM servers and their devices, AppleCare,
/// Activation Lock, the assigned server, built-in device management
/// (opt-in, `addBuiltInDeviceManagement()`, 1.17.0), audit events (Business
/// only), and the writes as activities. A write changes the devices at once
/// and its activity reports "in progress" on the first check and
/// "completed" after.
public nonisolated final class DemoAppleBusinessServer: DemoServer, @unchecked Sendable {
    struct Record {
        let device: DemoWorld.Device
        var serverID: String?
        var releasedDaysAgo: Double?
        var migrationStatus: String?
        var migrationDeadline: String?
    }

    struct Activity {
        var checks = 0
        var failed: Bool
    }

    public let organization: DemoWorld.Organization
    public let service: ABM.Service

    private let lock = NSLock()
    private var records: [String: Record] = [:]
    private var order: [String] = []
    private var activities: [String: Activity] = [:]
    private var activityTypesValue: [String] = []
    private var requestCountValue = 0
    /// By serial: the lock type when locked, "" when not, nil for no `isLocked`.
    private var activationLocks: [String: String?] = [:]
    private var managed: [String: Managed] = [:]
    private var executions: [String: Execution] = [:]
    private var commandTypesValue: [String] = []
    private let scenario: DemoScenario?
    private let now: Date
    private let pageSize: Int

    /// Activity types received, e.g. `ASSIGN_DEVICES`.
    public var activityTypes: [String] { lock.withLock { activityTypesValue } }
    /// Command types received by built-in device management, e.g. `DEVICE_LOCK`.
    public var commandTypes: [String] { lock.withLock { commandTypesValue } }
    /// Every request answered.
    public var requestCount: Int { lock.withLock { requestCountValue } }

    /// - Parameter pageSize: list items per page at most, to test paging.
    public init(organization: DemoWorld.Organization, scenario: DemoScenario? = nil, now: Date = Date(), pageSize: Int = 1_000) {
        self.organization = organization
        service = organization == .contoso ? .business : .school
        self.scenario = scenario
        self.now = now
        self.pageSize = max(pageSize, 1)
        for device in DemoWorld.devices(in: organization) {
            records[device.serial] = Record(device: device, serverID: device.appleServerID,
                                            releasedDaysAgo: device.releasedDaysAgo.map(Double.init))
            order.append(device.serial)
        }
    }

    /// The server a device is assigned to now.
    public func assignedServer(serial: String) -> String? {
        lock.withLock { records[serial.uppercased()]?.serverID }
    }

    public func isReleased(serial: String) -> Bool {
        lock.withLock { records[serial.uppercased()]?.releasedDaysAgo != nil }
    }

    // MARK: Opt-ins (1.17.0)

    /// The Activation Lock Apple reports for a device from now on: true
    /// (with `lockType`, USER or MDM) or false, or nil for an answer without
    /// `isLocked` (unknown). Every other device stays as it was (not locked),
    /// so apps that don’t call this see the same answers as before.
    public func setActivationLock(_ isLocked: Bool?, lockType: String = "USER", serial: String) {
        lock.withLock { activationLocks[serial.uppercased()] = .some(isLocked.map { $0 ? lockType : "" }) }
    }

    /// Adds Apple Business’s built-in device management, for an app that
    /// sends device commands (1.17.0, Apple Business only): a service
    /// "Contoso Built-in Management" with `DemoWorld.builtInDevices` (a Mac,
    /// a supervised iPad that never answers, and a supervised iPhone in Lost
    /// Mode and Activation Locked). Without it, the organization
    /// has no device in built-in management and other apps see the same
    /// answers as before. Commands change these devices until the app quits.
    public func addBuiltInDeviceManagement() {
        lock.withLock {
            guard service == .business, managed.isEmpty else { return }
            for device in DemoWorld.builtInDevices {
                records[device.serial] = Record(device: device, serverID: DemoWorld.builtInServerID)
                order.append(device.serial)
                managed[device.serial] = Managed(device: device)
            }
            if let iPhone = DemoWorld.builtInDevices.first(where: { $0.family == .iPhone }) {
                activationLocks[iPhone.serial] = .some("USER")
            }
        }
    }

    /// Whether a built-in managed device is in Lost Mode now; nil when it isn’t in built-in management.
    public func isInLostMode(serial: String) -> Bool? {
        lock.withLock { managed[serial.uppercased()]?.lostMode }
    }

    /// Whether a built-in managed device is locked now; nil when it isn’t in built-in management.
    public func isLocked(serial: String) -> Bool? {
        lock.withLock { managed[serial.uppercased()]?.locked }
    }

    // MARK: Requests

    public func respond(to request: DemoRequest) -> DemoResponse {
        lock.withLock {
            requestCountValue += 1
            guard DemoJSON.bearer(request)?.hasPrefix("demo-apple-\(service.scope)-") == true else {
                return Self.error(401, "UNAUTHORIZED", "Unauthorized", "The access token is missing or invalid.")
            }
            let path = request.pathSegments
            guard path.first == "v1" else { return Self.notFound() }
            if scenario == .missingPermission {
                return Self.error(403, "FORBIDDEN", "Forbidden", "This API account can’t read devices. (demo mode)")
            }
            switch (request.method, Array(path.dropFirst())) {
            case ("GET", ["orgDevices"]):
                // Apple’s filter on several serials: `filter[serialNumber]=A,B`
                let wanted = request.query["filter[serialNumber]"].map {
                    Set($0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).uppercased() })
                }
                return list(order.filter { wanted?.contains($0.uppercased()) ?? true }.compactMap { records[$0] }.map { ["type": "orgDevices", "id": $0.device.serial,
                                                                    "attributes": attributes($0)] }, request)
            case ("GET", let p) where p.count == 2 && p[0] == "orgDevices":
                guard let record = records[p[1].uppercased()] else { return Self.notFound() }
                return DemoJSON.response(200, ["data": ["type": "orgDevices", "id": record.device.serial,
                                                        "attributes": attributes(record)]])
            case ("GET", let p) where p.count == 3 && p[0] == "orgDevices":
                guard let record = records[p[1].uppercased()] else { return Self.notFound() }
                return deviceDetail(p[2], record)
            case ("GET", let p) where p.count == 4 && p[0] == "orgDevices" && p[2] == "relationships" && p[3] == "assignedServer":
                guard let record = records[p[1].uppercased()] else { return Self.notFound() }
                let data: Any = record.serverID.map { ["type": "mdmServers", "id": $0] } ?? NSNull()
                return DemoJSON.response(200, ["data": data])
            case ("GET", ["mdmServers"]):
                return list(servers.map { server in [
                    "type": "mdmServers", "id": server.id,
                    "attributes": ["serverName": server.name, "serverType": server.type,
                                   "createdDateTime": DemoWorld.iso(daysAgo: 700, from: now),
                                   "updatedDateTime": DemoWorld.iso(daysAgo: 30, from: now)],
                ] }, request)
            case ("GET", let p) where p.count == 4 && p[0] == "mdmServers" && p[2] == "relationships" && p[3] == "devices":
                guard servers.contains(where: { $0.id == p[1] }) else { return Self.notFound() }
                return list(order.filter { records[$0]?.serverID == p[1] }.map { ["type": "orgDevices", "id": $0] }, request)
            case ("GET", ["mdmDevices"]):
                return list(order.compactMap { managed[$0] }.map { ["type": "mdmDevices", "id": $0.device.udid,
                                                                    "attributes": managedAttributes($0)] }, request)
            case ("GET", let p) where p.count == 3 && p[0] == "mdmDevices" && p[2] == "details":
                guard let device = managed.values.first(where: { $0.device.udid == p[1] }) else { return Self.notFound() }
                return DemoJSON.response(200, ["data": ["type": "mdmDeviceDetails", "id": p[1],
                                                        "attributes": managedDetail(device)]])
            case ("POST", ["mdmCommandExecutions"]) where service == .business:
                return sendCommand(request.body)
            case ("GET", let p) where p.count == 2 && p[0] == "mdmCommandExecutions" && service == .business:
                return commandStatus(id: p[1])
            case ("GET", ["auditEvents"]):
                guard service == .business else { return Self.notFound() }
                return auditEvents(serial: request.query["filter[subjectId]"] ?? "")
            case ("POST", ["orgDeviceActivities"]):
                return submit(request.body)
            case ("GET", let p) where p.count == 2 && p[0] == "orgDeviceActivities":
                return activity(id: p[1])
            default:
                return Self.notFound()
            }
        }
    }

    // MARK: Reads

    private func attributes(_ record: Record) -> [String: Any] {
        let device = record.device
        var attributes: [String: Any] = [
            "serialNumber": device.serial,
            "deviceModel": device.model,
            "productFamily": device.family.rawValue,
            "productType": device.modelIdentifier,
            "status": record.serverID == nil ? "UNASSIGNED" : "ASSIGNED",
            "addedToOrgDateTime": DemoWorld.iso(daysAgo: 400 - Double(device.number), from: now),
            "updatedDateTime": DemoWorld.iso(daysAgo: 3, from: now),
            "purchaseSourceType": "RESELLER",
            "purchaseSourceId": "ZZDEMO1",
            "color": device.isComputer ? "MIDNIGHT" : "SILVER",
            "deviceCapacity": device.isComputer ? "512GB" : "128GB",
            "partNumber": "ZZ\(String(format: "%03d", device.number))DM/A",
            "wifiMacAddress": String(format: "00:00:5e:00:53:%02x", device.number),
            "isMdmMigrationCapable": device.isComputer,
        ]
        if let order = device.orderNumber {
            attributes["orderNumber"] = order
            attributes["orderDateTime"] = DemoWorld.iso(daysAgo: 410 - Double(device.number), from: now)
        }
        if let released = record.releasedDaysAgo { attributes["releasedFromOrgDateTime"] = DemoWorld.iso(daysAgo: released, from: now) }
        if let status = record.migrationStatus { attributes["mdmMigrationStatus"] = status }
        if let deadline = record.migrationDeadline { attributes["mdmMigrationDeadlineDateTime"] = deadline }
        return attributes
    }

    private func deviceDetail(_ part: String, _ record: Record) -> DemoResponse {
        let device = record.device
        switch part {
        case "appleCareCoverage":
            let active = device.appleCareDaysLeft >= 0
            return DemoJSON.response(200, ["data": [[
                "type": "appleCareCoverage", "id": "\(device.serial)-AC",
                "attributes": [
                    "description": device.isComputer ? "AppleCare+ for Mac" : "AppleCare+",
                    "status": active ? "ACTIVE" : "INACTIVE",
                    "startDateTime": DemoWorld.iso(daysAgo: 1095 - Double(device.appleCareDaysLeft), from: now),
                    "endDateTime": DemoWorld.iso(daysAgo: -Double(device.appleCareDaysLeft), from: now),
                    "paymentType": "PAID_UP_FRONT", "isRenewable": false, "isCanceled": false,
                ] as [String: Any],
            ]], "meta": ["paging": ["limit": 100]]])
        case "activationLockStatus":
            var attributes: [String: Any] = ["isLocked": false, "lockType": "NONE"]
            if let chosen = activationLocks[device.serial] {
                attributes = chosen.map { $0.isEmpty ? attributes : ["isLocked": true, "lockType": $0] } ?? [:]
            }
            return DemoJSON.response(200, ["data": ["type": "activationLockStatus", "id": device.serial,
                                                    "attributes": attributes]])
        default:
            return Self.notFound()
        }
    }

    private func auditEvents(serial: String) -> DemoResponse {
        guard let record = records[serial.uppercased()] else {
            return DemoJSON.response(200, ["data": [], "meta": ["paging": [:]]])
        }
        let device = record.device
        var events: [[String: Any]] = [[
            "type": "auditEvents", "id": "\(device.serial)-1",
            "attributes": ["eventDateTime": DemoWorld.iso(daysAgo: 400 - Double(device.number), from: now),
                           "type": "DEVICE_ADDED_TO_ORG", "actorName": "Contoso Reseller", "outcome": "SUCCESS",
                           "category": "DEVICE_INVENTORY", "subjectType": "DEVICE",
                           "eventDataPropertyKey": "deviceAddedToOrg",
                           "deviceAddedToOrg": ["purchaseSourceType": "RESELLER"]] as [String: Any],
        ]]
        if let server = DemoWorld.mdmServers(in: organization).first(where: { $0.id == device.appleServerID }) {
            events.append([
                "type": "auditEvents", "id": "\(device.serial)-2",
                "attributes": ["eventDateTime": DemoWorld.iso(daysAgo: 398 - Double(device.number), from: now),
                               "type": "DEVICE_ASSIGNED_TO_SERVER", "actorName": "Morgan Sample", "outcome": "SUCCESS",
                               "category": "DEVICE_MANAGEMENT", "subjectType": "DEVICE",
                               "eventDataPropertyKey": "deviceAssignedToServer",
                               "deviceAssignedToServer": ["targetServerName": server.name]] as [String: Any],
            ])
        }
        return DemoJSON.response(200, ["data": events, "meta": ["paging": ["limit": 100]]])
    }

    /// Apple’s `limit` and `links.next` paging, on this organization’s address.
    private func list(_ items: [[String: Any]], _ request: DemoRequest) -> DemoResponse {
        let limit = min(Int(request.query["limit"] ?? "") ?? 100, pageSize)
        let start = Int(request.query["cursor"] ?? "") ?? 0
        var body: [String: Any] = ["data": Array(items.dropFirst(start).prefix(limit)),
                                   "meta": ["paging": ["limit": limit, "total": items.count]]]
        if start + limit < items.count, var components = URLComponents(url: request.url, resolvingAgainstBaseURL: false) {
            var query = (components.queryItems ?? []).filter { $0.name != "cursor" }
            query.append(URLQueryItem(name: "cursor", value: "\(start + limit)"))
            components.queryItems = query
            body["links"] = ["self": request.url.absoluteString, "next": components.url?.absoluteString ?? ""]
        } else {
            body["links"] = ["self": request.url.absoluteString]
        }
        return DemoJSON.response(200, body)
    }

    // MARK: Writes

    private func submit(_ body: Data) -> DemoResponse {
        guard let data = DemoJSON.object(body)?["data"] as? [String: Any],
              let attributes = data["attributes"] as? [String: Any],
              let type = attributes["activityType"] as? String else {
            return Self.error(400, "PARAMETER_ERROR.INVALID", "Invalid request", "The activity can’t be read.")
        }
        let relationships = data["relationships"] as? [String: Any] ?? [:]
        let serials = (((relationships["devices"] as? [String: Any])?["data"]) as? [[String: Any]] ?? [])
            .compactMap { $0["id"] as? String }.map { $0.uppercased() }
        let server = ((relationships["mdmServer"] as? [String: Any])?["data"] as? [String: Any])?["id"] as? String
        let deadline = (attributes["activityTypeMetadata"] as? [String: Any])?["mdmMigrationDeadlineDateTime"] as? String
        guard !serials.isEmpty else {
            return Self.error(400, "PARAMETER_ERROR.REQUIRED", "Missing devices", "Choose at least one device.")
        }
        if type == "RELEASE_DEVICES", service != .business {
            return Self.error(400, "PARAMETER_ERROR.INVALID", "Invalid activity type", "Apple School Manager can’t release devices.")
        }
        if let server, !servers.contains(where: { $0.id == server }) {
            return Self.error(404, "NOT_FOUND", "MDM server not found", "No such MDM server.")
        }
        var failed = false
        for serial in serials {
            guard records[serial] != nil, records[serial]?.releasedDaysAgo == nil else { failed = true; continue }
            switch type {
            case "ASSIGN_DEVICES":
                records[serial]?.serverID = server
            case "UNASSIGN_DEVICES":
                records[serial]?.serverID = nil
            case "RELEASE_DEVICES":
                records[serial]?.serverID = nil
                records[serial]?.releasedDaysAgo = 0
            case "ASSIGN_DEVICES_WITH_MDM_MIGRATION_DEADLINE":
                records[serial]?.serverID = server
                records[serial]?.migrationStatus = "REQUESTED"
                records[serial]?.migrationDeadline = deadline
            case "UPDATE_MDM_MIGRATION_DEADLINE":
                records[serial]?.migrationDeadline = deadline
            case "CANCEL_MDM_MIGRATION":
                records[serial]?.migrationStatus = "FAILED"
            default:
                return Self.error(400, "PARAMETER_ERROR.INVALID", "Invalid activity type", "Unknown activity type.")
            }
        }
        activityTypesValue.append(type)
        let id = DemoSamples.uuid(0x8000 + activities.count + 1)
        activities[id] = Activity(failed: failed)
        return DemoJSON.response(201, ["data": ["type": "orgDeviceActivities", "id": id,
                                                "attributes": ["status": "IN_PROGRESS", "subStatus": "SUBMITTED",
                                                               "createdDateTime": DemoWorld.iso(daysAgo: 0, from: now)]]])
    }

    private func activity(id: String) -> DemoResponse {
        guard var activity = activities[id] else { return Self.notFound() }
        activity.checks += 1
        activities[id] = activity
        let done = activity.checks > 1
        let attributes: [String: Any] = done
            ? ["status": "COMPLETED", "subStatus": activity.failed ? "COMPLETED_WITH_FAILURE" : "COMPLETED_WITH_SUCCESS",
               "completedDateTime": DemoWorld.iso(daysAgo: 0, from: now)]
            : ["status": "IN_PROGRESS", "subStatus": "PROCESSING"]
        return DemoJSON.response(200, ["data": ["type": "orgDeviceActivities", "id": id, "attributes": attributes]])
    }

    /// The organization’s services, with built-in management once added.
    private var servers: [(id: String, name: String, type: String)] {
        var result = DemoWorld.mdmServers(in: organization).map { (id: $0.id, name: $0.name, type: "MDM") }
        if !managed.isEmpty {
            result.append((DemoWorld.builtInServerID, "\(DemoSamples.organization) Built-in Management", "APPLE_MDM"))
        }
        return result
    }

    private static func notFound() -> DemoResponse {
        error(404, "NOT_FOUND", "The specified resource does not exist", "There is no resource with this ID.")
    }

    private static func error(_ status: Int, _ code: String, _ title: String, _ detail: String) -> DemoResponse {
        DemoJSON.response(status, ["errors": [["id": DemoSamples.uuid(0xe000 + status), "status": "\(status)",
                                               "code": code, "title": title, "detail": detail]]])
    }
}

// MARK: - Built-in device management (1.17.0)

extension DemoAppleBusinessServer {
    /// A device in built-in management and its state, which commands change.
    struct Managed {
        let device: DemoWorld.Device
        var lostMode = false
        var locked = false
        var erased = false

        init(device: DemoWorld.Device) {
            self.device = device
            lostMode = device.family == .iPhone
        }

        /// Every built-in-managed demo device is supervised, as automated
        /// device enrollment makes them (1.17.3: the Mac too, so Lock reaches it).
        var isSupervised: Bool { true }
        /// The iPad never answers (switched off), so “waiting for the device” shows.
        var answers: Bool { device.family != .iPad }
    }

    /// One command execution: what each device will answer, and how often it was read.
    struct Execution {
        let commandType: String
        var reads = 0
        /// By serial: nil once acknowledged, else the error the device answers.
        var results: [(serial: String, error: (code: Int, text: String)?, answers: Bool)]
        let accepted: Int
        let rejected: Int
    }

    func managedAttributes(_ device: Managed) -> [String: Any] {
        ["serialNumber": device.device.serial, "deviceName": device.device.name,
         "productFamily": device.device.family.managedFamily, "deviceModel": device.device.model]
    }

    func managedDetail(_ device: Managed) -> [String: Any] {
        // never a location: Apple’s details have none, and demo mode adds none
        [
            "lastCheckInDateTime": DemoWorld.iso(daysAgo: device.answers ? 0.01 : 9, from: now),
            "osVersion": device.device.osVersion,
            "platform": device.device.isComputer ? "macOS" : "iOS",
            "deviceLockStatus": device.locked ? "LOCKED" : "UNLOCKED",
            "deviceEraseStatus": device.erased ? "ERASED" : "NOT_ERASED",
            "lostModeStatus": device.lostMode ? "ENABLED" : "DISABLED",
            "isSupervised": device.isSupervised,
        ]
    }

    /// Apple’s send: up to 100 serial numbers; unknown or erased devices are
    /// rejected (counted only, as Apple does); what each device will answer
    /// is decided now, its state changes when it acknowledges.
    func sendCommand(_ body: Data) -> DemoResponse {
        guard let data = DemoJSON.object(body)?["data"] as? [String: Any], data["type"] as? String == "mdmCommandExecutions",
              let attributes = data["attributes"] as? [String: Any],
              let type = attributes["commandType"] as? String else {
            return Self.demoError(400, "PARAMETER_ERROR.INVALID", "Invalid request", "The command can’t be read.")
        }
        let known = ["DEVICE_LOCK", "ERASE_DEVICE", "CLEAR_PASSCODE", "ENABLE_LOST_MODE", "DISABLE_LOST_MODE", "PLAY_LOST_MODE_SOUND"]
        guard known.contains(type) else {
            return Self.demoError(400, "PARAMETER_ERROR.INVALID", "Invalid command type", "Demo mode doesn’t send \(type).")
        }
        let serials = (attributes["targets"] as? [[String: Any]] ?? []).compactMap { $0["serialNumber"] as? String }
            .map { $0.uppercased() }
        guard !serials.isEmpty else {
            return Self.demoError(400, "PARAMETER_ERROR.REQUIRED", "Missing devices", "Choose at least one device.")
        }
        guard serials.count <= ABM.commandBatchSize else {
            return Self.demoError(400, "PARAMETER_ERROR.INVALID", "Too many devices", "Send to 100 devices at most.")
        }
        if type == "ENABLE_LOST_MODE" {
            let parameters = attributes["commandParam"] as? [String: Any] ?? [:]
            let message = (parameters["message"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let phone = (parameters["phoneNumber"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !message.isEmpty || !phone.isEmpty else {
                return Self.demoError(422, "ENTITY_ERROR.ATTRIBUTE.REQUIRED", "Missing message",
                                      "Lost Mode needs a message or a phone number. (demo mode)")
            }
        }
        var results: [(serial: String, error: (code: Int, text: String)?, answers: Bool)] = []
        var rejected = 0
        for serial in serials {
            guard let device = managed[serial], !device.erased else { rejected += 1; continue }
            results.append((serial, Self.demoAnswer(type, device), device.answers))
        }
        commandTypesValue.append(type)
        // every device rejected: Apple answers with no execution to follow
        // (an empty ID) and no reason (1.17.1)
        if results.isEmpty {
            return DemoJSON.response(201, ["data": ["type": "mdmCommandExecutions", "id": "",
                                                    "attributes": ["commandType": type, "channel": "DEVICE",
                                                                   "devicesAccepted": 0, "devicesRejected": rejected]]])
        }
        let id = DemoSamples.uuid(0x9000 + executions.count + 1)
        executions[id] = Execution(commandType: type, results: results, accepted: results.count, rejected: rejected)
        return DemoJSON.response(201, ["data": ["type": "mdmCommandExecutions", "id": id,
                                                "attributes": ["commandType": type, "channel": "DEVICE",
                                                               "devicesAccepted": results.count, "devicesRejected": rejected,
                                                               "createdDateTime": DemoWorld.iso(daysAgo: 0, from: now)]]])
    }

    /// What a device answers a command, decided from its state when sent:
    /// nil acknowledges.
    static func demoAnswer(_ type: String, _ device: Managed) -> (code: Int, text: String)? {
        let isMac = device.device.isComputer
        switch type {
        case "DEVICE_LOCK":
            guard isMac else { return (12021, "Lock goes to a Mac here. (demo mode)") }
            if !device.isSupervised { return (12064, "The device isn’t supervised. (demo mode)") }
            if device.locked { return (12021, "The Mac is already locked. (demo mode)") }
        case "CLEAR_PASSCODE":
            if isMac { return (12021, "Clear Passcode goes to an iPhone or iPad. (demo mode)") }
            if !device.isSupervised { return (12064, "The device isn’t supervised. (demo mode)") }
        case "ENABLE_LOST_MODE", "DISABLE_LOST_MODE", "PLAY_LOST_MODE_SOUND":
            if isMac { return (12021, "Lost Mode goes to an iPhone or iPad. (demo mode)") }
            if !device.isSupervised { return (12064, "The device isn’t supervised. (demo mode)") }
            if type == "ENABLE_LOST_MODE", device.lostMode { return (12021, "The device is already in Lost Mode. (demo mode)") }
            if type != "ENABLE_LOST_MODE", !device.lostMode { return (12021, "The device isn’t in Lost Mode. (demo mode)") }
            return nil
        default:
            return nil
        }
        // a device in Lost Mode refuses everything but Lost Mode and erase
        if device.lostMode { return (MDMCommand.lostModeErrorCode, "The device is in Lost Mode. (demo mode)") }
        return nil
    }

    /// The status: every device pending on the first read; from the second,
    /// each answers (and changes) except the Mac that never answers.
    func commandStatus(id: String) -> DemoResponse {
        guard var execution = executions[id] else { return Self.notFound() }
        execution.reads += 1
        let answered = execution.reads > 1
        var devices: [[String: Any]] = []
        var counts = (pending: 0, acknowledged: 0, error: 0)
        for result in execution.results {
            guard answered, result.answers else {
                counts.pending += 1
                devices.append(["serialNumber": result.serial, "status": "Pending"])
                continue
            }
            if let error = result.error {
                counts.error += 1
                devices.append(["serialNumber": result.serial, "status": "Error",
                                "respondedAtDateTime": DemoWorld.iso(daysAgo: 0, from: now),
                                "errorChain": [["localizedDescription": error.text, "errorCode": error.code,
                                                "errorDomain": "MCMDMErrorDomain"]]])
            } else {
                counts.acknowledged += 1
                if execution.reads == 2 { apply(execution.commandType, serial: result.serial) }
                devices.append(["serialNumber": result.serial, "status": "Acknowledged",
                                "respondedAtDateTime": DemoWorld.iso(daysAgo: 0, from: now)])
            }
        }
        executions[id] = execution
        return DemoJSON.response(200, ["data": ["type": "mdmCommandExecutions", "id": id, "attributes": [
            "commandType": execution.commandType, "channel": "DEVICE",
            "devicesAccepted": execution.accepted, "devicesRejected": execution.rejected,
            "statusSummary": ["total": execution.results.count, "pending": counts.pending,
                              "acknowledged": counts.acknowledged, "error": counts.error],
            "perDeviceStatus": devices,
        ] as [String: Any]]])
    }

    private func apply(_ type: String, serial: String) {
        switch type {
        case "DEVICE_LOCK": managed[serial]?.locked = true
        case "ERASE_DEVICE": managed[serial]?.erased = true
        case "ENABLE_LOST_MODE": managed[serial]?.lostMode = true
        case "DISABLE_LOST_MODE": managed[serial]?.lostMode = false
        default: break
        }
    }

    static func demoError(_ status: Int, _ code: String, _ title: String, _ detail: String) -> DemoResponse {
        DemoJSON.response(status, ["errors": [["id": DemoSamples.uuid(0xe000 + status), "status": "\(status)",
                                               "code": code, "title": title, "detail": detail]]])
    }
}
