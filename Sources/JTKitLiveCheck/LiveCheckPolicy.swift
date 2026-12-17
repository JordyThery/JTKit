import Foundation

/// One request as the live check sees it, before it’s sent.
public nonisolated struct LiveRequest: Sendable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method.uppercased()
        self.url = url
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        self.body = body
    }

    public init(_ request: URLRequest, body: Data?) {
        self.init(method: request.httpMethod ?? "GET", url: request.url ?? URL(filePath: "/"),
                  headers: request.allHTTPHeaderFields ?? [:], body: body ?? request.httpBody ?? Data())
    }

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

extension LiveRequest: CustomStringConvertible {
    /// Method, host and path only: no query, header or body (they can hold
    /// tokens, secrets and serial numbers).
    public var description: String {
        "\(method) \(url.host() ?? "")\(url.path(percentEncoded: false))"
    }
}

/// What the live check decided about a request.
public nonisolated enum LiveDecision: Sendable, Equatable {
    case allow(Allowed)
    case refuse(String)

    public nonisolated struct Allowed: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case signIn, read
            /// A new object named `name`; recorded in the ledger when it succeeds.
            case create(name: String)
            /// A change to (or action on) an object in the ledger.
            case change
            case delete
            /// A command to listed test devices (`DeviceCommands`); an
            /// interruptive one is sent only after the serial prompt.
            case command(name: String, level: DeviceCommandLevel, serials: [String])
        }
        public var kind: Kind
        public var role: String
        /// See `Ledger.Item.target`.
        public var target: String
        public var resource: String?
        public var id: String?
    }

    public var isAllowed: Bool {
        if case .allow = self { return true }
        return false
    }
}

/// The live-check rules, enforced before anything is sent:
/// 1. A host, environment, Entra tenant or Apple client ID not on the
///    allow-list is refused.
/// 2. Read-only tenants get GET only; besides that only sign-in and sign-out
///    at the exact Jamf, Microsoft and Apple token paths. Every Apple
///    activity (`orgDeviceActivities`) is refused, and so is every Apple
///    Business device command (`mdmCommandExecutions`, 1.17.0), reads of
///    their status included.
/// 3. Full and create-and-remove tenants: a create is refused unless the
///    object’s name starts with the run’s prefix; an update or delete is
///    refused unless the object is in the ledger. MDM commands are refused.
/// 4. Graph: the bearer token’s tenant ID must be on the allow-list.
/// 5. Graph writes: no `$batch`; assignments only to a group (and
///    filter) this run created, never All devices or All users; compliance
///    actions only "block"; a permanent delete from Entra’s deleted items
///    only for a group this run created and removed.
/// 6. Jamf writes: no scope to all computers, all mobile devices or all
///    users, and every group in a scope is a group this run created.
/// 7. Device commands (1.1.0): only to the tenant’s listed test devices, at
///    most 3 devices a run; interruptive ones only after the serial prompt
///    (`DeviceCommands`). Without listed devices none are sent. Never an
///    interruptive one to a device listed `interruptive: false`, nor to the
///    Mac the release check runs on (1.3.0).
/// 8. Production tenants: reads without `--include-production` when the
///    allow-list says `productionReads`; never a write. An entry with
///    `productionTestDevices` also takes Blank Push, Update Inventory and
///    check-in to its listed devices, never an interruptive command (1.3.0).
/// 9. Azure Storage (Intune app uploads, 1.3.3): only PUTs to the exact address
///    (host and path) Graph gave in a content file of an app this run
///    created; every other Azure Storage request is refused.
public nonisolated final class LiveCheckPolicy: @unchecked Sendable {
    public let entries: [AllowList.Entry]
    public let includeProduction: Bool
    /// The run’s prefix, e.g. `"JTKTEST JD 1027-1432"`; every created object’s name starts with it.
    public let prefix: String
    public let ledger: Ledger
    /// Off during the release check’s first stages: every tenant is then
    /// treated as read only, whatever the allow-list says.
    public let writesAllowed: Bool
    /// Production tenants are read without `includeProduction` (the allow-list’s `productionReads`).
    public let productionReads: Bool
    /// The run’s `device-commands.jsonl`: the device limit counts every test process’s commands.
    public let commandsFile: URL?
    /// Asks the serial prompt for an interruptive command; nil: none is ever sent.
    public let confirmer: InterruptiveConfirmer?
    /// The serial number of the Mac the release check runs on (uppercased):
    /// no interruptive command goes to it. Nil (unreadable): none goes anywhere.
    let thisMacSerial: String?
    let devices = DeviceRegistry()
    /// The allow-list’s public hosts, lowercased (see `AllowList.publicHosts`).
    let publicHosts: Set<String>

    private let lock = NSLock()
    private var sentCommands: [SentDeviceCommand] = []
    /// Earlier runs’ JTKTEST groups in Entra’s recycle bin the sweep may
    /// purge, by target (`LiveCheckRun.adoptDeletedGroupForPurge`).
    private var purgeable: [String: Set<String>] = [:]
    /// Apple’s access tokens, which carry no organization, by the client they were issued to.
    private var appleTokens: [String: String] = [:]
    /// Azure Storage addresses ("host/path", lowercased, no SAS query) Graph
    /// gave for content files of apps this run created (rule 9).
    private var storageUploads: [String: (role: String, target: String, appID: String)] = [:]
    /// Devices claimed by commands decided but maybe not yet recorded (`decideCommand`).
    private let commandLock = NSLock()
    /// Devices of commands decided but not yet sent (or skipped), per
    /// target: how many such commands name each serial.
    private var reservedDevices: [String: [String: Int]] = [:]

    /// - Parameters:
    ///   - allowList: the loaded allow-list.
    ///   - roles: the roles this run uses; every other entry is refused.
    ///   - productionReads: production tenants are read without `includeProduction`.
    ///   - commandsFile: the run’s `device-commands.jsonl` (`LiveCheckRun` passes it).
    ///   - confirmer: the serial prompt for interruptive commands.
    public convenience init(allowList: AllowList, roles: Set<String>?, includeProduction: Bool, prefix: String, ledger: Ledger,
                            writesAllowed: Bool = true, productionReads: Bool? = nil, commandsFile: URL? = nil,
                            confirmer: InterruptiveConfirmer? = nil) {
        self.init(allowList: allowList, roles: roles, includeProduction: includeProduction, prefix: prefix, ledger: ledger,
                  writesAllowed: writesAllowed, productionReads: productionReads, commandsFile: commandsFile,
                  confirmer: confirmer, thisMacSerial: ThisMac.serialNumber)
    }

    /// - Parameter thisMacSerial: the Mac the check runs on (tests pass a made-up one).
    init(allowList: AllowList, roles: Set<String>?, includeProduction: Bool, prefix: String, ledger: Ledger,
         writesAllowed: Bool = true, productionReads: Bool? = nil, commandsFile: URL? = nil,
         confirmer: InterruptiveConfirmer? = nil, thisMacSerial: String?) {
        self.thisMacSerial = thisMacSerial?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        entries = allowList.entries(roles: roles)
        // the same rule as loading the file: a tenant's or a sign-in service's
        // host is never public, also for a list built in code
        publicHosts = allowList.validPublicHosts
        self.writesAllowed = writesAllowed
        self.productionReads = productionReads ?? (allowList.productionReads ?? false)
        self.commandsFile = commandsFile
        self.confirmer = confirmer
        self.includeProduction = includeProduction
        self.prefix = prefix
        self.ledger = ledger
    }

    /// Allows the permanent delete of one deleted group (named as a test
    /// object; checked by `LiveCheckRun`).
    func allowPurge(target: String, id: String) {
        _ = lock.withLock { purgeable[target.lowercased(), default: []].insert(id.lowercased()) }
    }

    /// Remembers an Apple access token issued to an allow-listed client.
    func recordAppleToken(_ token: String, clientID: String) {
        lock.withLock { appleTokens[token] = clientID }
    }

    // MARK: Deciding

    public func decide(_ request: LiveRequest) -> LiveDecision {
        guard let host = request.url.host()?.lowercased(), request.url.scheme?.lowercased() == "https" else {
            return .refuse("Only https requests to allow-listed tenants are sent")
        }
        let path = request.url.path(percentEncoded: false)
        if publicHosts.contains(host) {
            return Self.decidePublic(request, host: host)
        }
        if Self.isAzureStorage(host) {
            return decideStorageUpload(request, host: host, path: path)
        }
        switch identify(request, host: host, path: path) {
        case .failure(let refusal):
            return .refuse(refusal.reason)
        case .success(let (entry, target, isSignIn)):
            if entry.production && !includeProduction {
                let isRead = request.method == "GET" || request.method == "HEAD"
                // an opted-in entry’s device commands: decideCommand decides
                let isCommand = entry.productionTestDevices == true && !Self.isApple(entry.service)
                    && Self.isDeviceCommand(path.lowercased(), method: request.method)
                guard productionReads && (isSignIn || isRead || isCommand) else {
                    return .refuse(productionReads
                                   ? "\(entry.role) is a production tenant: \(request.method) refused, it’s only read"
                                   : "\(entry.role) is a production tenant; it’s only read with --include-production")
                }
            }
            if isSignIn {
                return .allow(.init(kind: .signIn, role: entry.role, target: target, resource: nil, id: nil))
            }
            return decideAccess(request, entry: entry, target: target, path: path)
        }
    }

    struct Refusal: Error { var reason: String }

    /// Which allow-listed tenant a request is for, and whether it’s a sign-in.
    private func identify(_ request: LiveRequest, host: String, path: String) -> Result<(AllowList.Entry, String, Bool), Refusal> {
        let segments = path.split(separator: "/").map(String.init)

        // Jamf Platform gateway: one host per region; the environment is a header.
        if let region = Self.platformRegion(host: host) {
            let platform = entries.filter { $0.service == .jamfPlatform && $0.region?.lowercased() == region }
            if request.method == "POST" && segments == ["auth", "token"] {
                guard let entry = platform.first else { return .failure(Refusal(reason: "No allow-listed Jamf Platform tenant in region \(region)")) }
                return .success((entry, "platform-signin:\(region)", true))
            }
            guard let environment = request.header("X-Environment-Id")?.lowercased() else {
                return .failure(Refusal(reason: "A Jamf Platform request without an environment can’t be matched to the allow-list"))
            }
            guard let entry = platform.first(where: { $0.environmentID?.lowercased() == environment }) else {
                return .failure(Refusal(reason: "Jamf Platform environment \(environment) isn’t on the allow-list"))
            }
            return .success((entry, "platform:\(environment)", false))
        }

        // Microsoft sign-in: the tenant is the first path segment.
        if host == "login.microsoftonline.com" {
            guard let tenant = segments.first?.lowercased(),
                  let entry = entries.first(where: { $0.service == .intune && $0.entraTenantID?.lowercased() == tenant })
            else { return .failure(Refusal(reason: "This Microsoft tenant isn’t on the allow-list")) }
            guard request.method == "POST", Array(segments.dropFirst()) == ["oauth2", "v2.0", "token"] else {
                return .failure(Refusal(reason: "Only Microsoft’s token endpoint is allowed"))
            }
            return .success((entry, "intune:\(tenant)", true))
        }

        // Graph: the token says which tenant (rule 4).
        if host == "graph.microsoft.com" {
            guard let tenant = Self.bearerTenantID(request.header("Authorization")) else {
                return .failure(Refusal(reason: "A Graph request without a readable token tenant is refused"))
            }
            guard let entry = entries.first(where: { $0.service == .intune && $0.entraTenantID?.lowercased() == tenant }) else {
                return .failure(Refusal(reason: "Microsoft tenant \(tenant) isn’t on the allow-list"))
            }
            return .success((entry, "intune:\(tenant)", false))
        }

        // Apple sign-in: the client ID is in the form body.
        if host == "account.apple.com" {
            guard request.method == "POST", path == "/auth/oauth2/v2/token" else {
                return .failure(Refusal(reason: "Only Apple’s token endpoint is allowed"))
            }
            guard let clientID = Self.formValue("client_id", in: request.body),
                  let entry = entries.first(where: { Self.isApple($0.service) && $0.clientID == clientID })
            else { return .failure(Refusal(reason: "This Apple organization isn’t on the allow-list")) }
            return .success((entry, "apple:\(clientID)", true))
        }

        // Apple’s API: only tokens issued to an allow-listed client here.
        if host == "api-business.apple.com" || host == "api-school.apple.com" {
            let token = Self.bearer(request.header("Authorization"))
            guard let token, let clientID = lock.withLock({ appleTokens[token] }),
                  let entry = entries.first(where: { Self.isApple($0.service) && $0.clientID == clientID })
            else { return .failure(Refusal(reason: "An Apple request whose token wasn’t issued to an allow-listed organization")) }
            return .success((entry, "apple:\(clientID)", false))
        }

        // Jamf Pro and Jamf School, by hostname.
        guard let entry = entries.first(where: { ($0.service == .jamfPro || $0.service == .jamfSchool) && $0.hosts.contains(host) }) else {
            return .failure(Refusal(reason: "\(host) isn’t on the allow-list"))
        }
        let target = entry.host?.lowercased() ?? host
        let isSignIn = request.method == "POST" && Self.jamfSignInPaths.contains(path)
        return .success((entry, target, isSignIn))
    }

    private func decideAccess(_ request: LiveRequest, entry: AllowList.Entry, target: String, path: String) -> LiveDecision {
        let lowered = path.lowercased()
        let role = entry.role
        if Self.isApple(entry.service) && lowered.contains("orgdeviceactivities") {
            return .refuse("Apple Business or Apple School Manager activities are never run")
        }
        if Self.isApple(entry.service) && lowered.contains("mdmcommandexecutions") {
            return .refuse(Self.appleCommandRefusal)
        }
        if request.method != "GET" && request.method != "HEAD" && Self.isLostModeCommand(lowered, body: request.body) {
            return .refuse(Self.lostModeRefusal)
        }
        if Self.isSecretRead(lowered) || Self.selectsSecret(request.url) {
            return .refuse("Device secrets (FileVault key, Recovery Lock, lock PIN, local admin password, Activation Lock bypass code, unlock token) are never read in a live check")
        }
        let isRead = request.method == "GET" || request.method == "HEAD"
        if isRead {
            return .allow(.init(kind: .read, role: role, target: target, resource: nil, id: nil))
        }
        if Self.isDeviceCommand(lowered, method: request.method) && !Self.isApple(entry.service) {
            return decideCommand(request, entry: entry, target: target)
        }
        guard entry.access != .readOnly else {
            return .refuse("\(role) is read only: \(request.method) refused")
        }
        guard writesAllowed else {
            return .refuse("Writes are off in this stage of the release check: \(request.method) refused")
        }
        if target.hasPrefix("intune:") {
            if let refusal = graphRefusal(request, target: target, path: lowered) { return .refuse(refusal) }
            if let deleted = Self.deletedItemID(path) {
                // Entra’s recycle bin: a permanent delete, only of a group
                // this run created (not one an earlier run left) and already
                // deleted.
                guard request.method == "DELETE" else { return .refuse("Only a permanent delete is sent to deleted items") }
                let ownGroup = ledger.item(target: target, resource: "groups", id: deleted).map { !$0.fromSweep && $0.removed } ?? false
                let adopted = lock.withLock { purgeable[target.lowercased()]?.contains(deleted.lowercased()) == true }
                guard ownGroup || adopted else {
                    return .refuse("deleted item \(deleted) isn’t a group this run created and removed, nor a JTKTEST group the sweep found: permanent delete refused")
                }
                return .allow(.init(kind: .delete, role: role, target: target, resource: "deleteditems", id: deleted))
            }
        }
        if let refusal = membershipRefusal(request, target: target, path: lowered) {
            return .refuse(refusal)
        }
        if !target.hasPrefix("intune:"), let refusal = jamfScopeRefusal(request, target: target) {
            return .refuse(refusal)
        }
        let reference = Self.objectReference(path)
        switch request.method {
        case "POST" where reference.id == nil || reference.isClassicCreate:
            guard let resource = reference.resource else { return .refuse("A POST with no object type is refused") }
            if let failure = ledger.saveFailure {
                return .refuse("Creates are refused once the ledger can’t be saved: \(failure)")
            }
            guard let name = Self.objectName(in: request.body) else {
                return .refuse("A create without a readable name is refused")
            }
            guard name.hasPrefix(prefix) else {
                return .refuse("“\(name)” doesn’t start with the run’s prefix “\(prefix)”")
            }
            return .allow(.init(kind: .create(name: name), role: role, target: target, resource: resource, id: nil))
        case "POST", "PUT", "PATCH", "DELETE":
            guard let resource = reference.resource, let id = reference.id else {
                return .refuse("A \(request.method) that names no object is refused (tenant-wide settings are never changed)")
            }
            guard ledger.contains(target: target, resource: resource, id: id) else {
                return .refuse("\(resource) \(id) wasn’t created by this run: \(request.method) refused")
            }
            return .allow(.init(kind: request.method == "DELETE" ? .delete : .change, role: role, target: target, resource: resource, id: id))
        default:
            return .refuse("\(request.method) is refused")
        }
    }

    // MARK: Device commands

    private func decideCommand(_ request: LiveRequest, entry: AllowList.Entry, target: String) -> LiveDecision {
        // production is only read, also with --include-production, unless the
        // entry opts in to non-interruptive commands to its test devices
        guard !entry.production || entry.productionTestDevices == true else {
            return .refuse("\(entry.role) is a production tenant: device commands are never sent")
        }
        let listed = entry.testDeviceSerials
        guard !listed.isEmpty else { return .refuse("Device commands are never sent in a live check") }
        guard writesAllowed else {
            return .refuse("Writes are off in this stage of the release check: \(request.method) refused")
        }
        let command = DeviceCommands.classify(request)
        guard !command.references.isEmpty else {
            return .refuse("\(command.name) names no device: refused")
        }
        var serials = Set<String>()
        let family = DeviceRegistry.family(of: request.url.path(percentEncoded: false))
        for reference in command.references {
            guard let device = devices.device(target: target, reference: reference, family: family) else {
                return .refuse("\(command.name) to a device that isn’t one of \(entry.role)’s test devices is refused")
            }
            serials.insert(device.serial)
        }
        if command.level == .interruptive, let refusal = interruptiveRefusal(command, entry: entry, serials: serials) {
            return .refuse(refusal)
        }
        // checked and claimed in one step: two commands at once can’t both
        // take the last device
        let withinLimit = commandLock.withLock {
            let earlier = Set(sentDeviceCommands().filter { $0.target == target.lowercased() }.map(\.serial))
                .union((reservedDevices[target.lowercased()] ?? [:]).keys)
            guard earlier.union(serials).count <= DeviceCommands.maxDevicesPerRun else { return false }
            for serial in serials { reservedDevices[target.lowercased(), default: [:]][serial, default: 0] += 1 }
            return true
        }
        guard withinLimit else {
            return .refuse("At most \(DeviceCommands.maxDevicesPerRun) devices get commands in a run: \(command.name) to another one is refused")
        }
        return .allow(.init(kind: .command(name: command.name, level: command.level, serials: serials.sorted()),
                            role: entry.role, target: target, resource: nil, id: nil))
    }

    /// Why an interruptive command can’t go to these devices, whatever the
    /// serial prompt would answer; nil when it may be asked. No serial in
    /// the reason (it goes to the report).
    private func interruptiveRefusal(_ command: DeviceCommandRequest, entry: AllowList.Entry, serials: Set<String>) -> String? {
        if entry.production {
            return "\(entry.role) is a production tenant: its test devices get Blank Push, Update Inventory and check-in only; \(command.name) is refused"
        }
        if serials.contains(where: { entry.testDevice(serial: $0)?.interruptive == false }) {
            return "\(command.name) is refused: that test device of \(entry.role) takes non-interruptive commands only"
        }
        guard let thisMacSerial else {
            return "\(command.name) is refused: this Mac’s serial number can’t be read, so no interruptive command is sent"
        }
        if serials.contains(thisMacSerial) {
            return "\(command.name) is refused: no interruptive command ever goes to the Mac this release check runs on"
        }
        return nil
    }

    /// The prompts an interruptive command needs, one per device.
    func prompts(for allowed: LiveDecision.Allowed, references: [String], family: String? = nil) -> [InterruptivePrompt] {
        guard case .command(let name, _, let serials) = allowed.kind else { return [] }
        let entry = entries.first { $0.role == allowed.role }
        return serials.map { serial in
            let learned = references.lazy.compactMap { self.devices.device(target: allowed.target, reference: $0, family: family) }
                .first { $0.serial == serial }?.name
            let listed = entry?.testDevices?.first { $0.serial.uppercased() == serial }?.name
            return InterruptivePrompt(command: name, deviceName: learned ?? listed ?? "the test device", tenant: allowed.role,
                                      expectedSerial: serial)
        }
    }

    /// Records a command sent, for the device limit.
    func recordSent(_ allowed: LiveDecision.Allowed) {
        guard case .command(let name, let level, let serials) = allowed.kind else { return }
        let sent = serials.map { SentDeviceCommand(role: allowed.role, target: allowed.target.lowercased(), serial: $0,
                                                   command: name, level: level) }
        lock.withLock { sentCommands += sent }
        if let commandsFile {
            for command in sent {
                if let line = try? JSONEncoder().encode(command) { LiveCheckNetwork.appendLine(line, to: commandsFile) }
            }
        }
        // counted as sent now, no longer as reserved
        releaseReservation(allowed)
    }

    /// Gives back the devices a decided command reserved, when it isn’t sent
    /// (skipped or answered wrongly at the serial prompt, or the run stopped)
    /// or once it is recorded as sent. A command that reached the server
    /// stays counted, whatever its answer.
    func releaseReservation(_ allowed: LiveDecision.Allowed) {
        guard case .command(_, _, let serials) = allowed.kind else { return }
        let target = allowed.target.lowercased()
        commandLock.withLock {
            for serial in serials {
                guard let count = reservedDevices[target]?[serial] else { continue }
                reservedDevices[target]?[serial] = count > 1 ? count - 1 : nil
            }
        }
    }

    /// Commands sent so far in the run: the file shared by its test
    /// processes, or this process’s own without one.
    public func sentDeviceCommands() -> [SentDeviceCommand] {
        guard let commandsFile else { return lock.withLock { sentCommands } }
        guard let text = try? String(contentsOf: commandsFile, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(SentDeviceCommand.self, from: Data($0.utf8)) }
    }

    /// Learns the listed test devices’ IDs from a read’s answer.
    func learnDevices(from body: Data, target: String, role: String, path: String = "") {
        guard let entry = entries.first(where: { $0.role == role }) else { return }
        devices.learn(from: body, target: target, listed: entry.testDeviceSerials, family: DeviceRegistry.family(of: path))
    }

    // MARK: Azure Storage (rule 9)

    static func isAzureStorage(_ host: String) -> Bool {
        host.hasSuffix(".blob.core.windows.net")
    }

    /// Learns the Azure Storage address of an app content file from Graph's
    /// answer (`…/mobileApps/{id}/…/contentVersions/{v}/files/{f}`), only
    /// for an app in the ledger and only an https Azure Storage address.
    func learnStorageUpload(from body: Data, target: String, role: String, path: String) {
        guard target.hasPrefix("intune:") else { return }
        let segments = path.lowercased().split(separator: "/").map(String.init)
        guard let apps = segments.firstIndex(of: "mobileapps"), apps + 1 < segments.count,
              segments.contains("contentversions"), segments.contains("files") else { return }
        let appID = segments[apps + 1]
        guard ledger.contains(target: target, resource: "mobileApps", id: appID),
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let address = object["azureStorageUri"] as? String, let url = URL(string: address),
              url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(), Self.isAzureStorage(host) else { return }
        let key = host + url.path(percentEncoded: false).lowercased()
        lock.withLock { storageUploads[key] = (role, target, appID) }
    }

    /// An upload block or block list to an address learned for this run's app.
    private func decideStorageUpload(_ request: LiveRequest, host: String, path: String) -> LiveDecision {
        guard let upload = lock.withLock({ storageUploads[host + path.lowercased()] }) else {
            return .refuse("Azure Storage: only an upload to an address Graph gave for an app this run created is sent")
        }
        guard request.method == "PUT" else { return .refuse("Azure Storage: only uploads (PUT) are sent") }
        guard let entry = entries.first(where: { $0.role == upload.role }), !entry.production, entry.access != .readOnly else {
            return .refuse("Azure Storage: \(upload.role) takes no writes")
        }
        guard writesAllowed else { return .refuse("Writes are off in this stage of the release check: PUT refused") }
        return .allow(.init(kind: .change, role: upload.role, target: upload.target, resource: "mobileApps", id: upload.appID))
    }

    // MARK: Graph

    /// Graph writes: no `$batch` (its requests can’t be checked one by one);
    /// assignments only to groups (and filters) this run created, never All
    /// devices, All users or any other group; compliance actions only "block"
    /// (retire, wipe, lock and notifications are device actions or reach people).
    private func graphRefusal(_ request: LiveRequest, target: String, path: String) -> String? {
        if path.split(separator: "/").contains("$batch") {
            return "Graph $batch is refused: the requests inside it can’t be checked one by one"
        }
        guard !request.body.isEmpty, let body = try? JSONSerialization.jsonObject(with: request.body) else { return nil }
        var refusal: String?
        Self.visitObjects(in: body) { object in
            guard refusal == nil else { return }
            if let action = object["actionType"] as? String, action.lowercased() != "block" {
                refusal = "Compliance action “\(action)” is refused: only “block” is sent in a live check"
                return
            }
            // An assignment target: its type says so, or it names a group.
            let type = (object["@odata.type"] as? String)?.lowercased() ?? ""
            guard type.hasSuffix("assignmenttarget") || object["groupId"] != nil else { return }
            switch type {
            case "#microsoft.graph.groupassignmenttarget", "#microsoft.graph.exclusiongroupassignmenttarget":
                break
            case "#microsoft.graph.alldevicesassignmenttarget":
                refusal = "An assignment to All devices is refused"
                return
            case "#microsoft.graph.alllicensedusersassignmenttarget":
                refusal = "An assignment to All users is refused"
                return
            default:
                refusal = "An assignment target of type “\(type.isEmpty ? "none" : type)” is refused"
                return
            }
            guard let group = object["groupId"] as? String,
                  let item = ledger.item(target: target, resource: "groups", id: group), !item.fromSweep, !item.removed
            else {
                refusal = "An assignment to group \(object["groupId"] as? String ?? "(none)") is refused: only a group this run created"
                return
            }
            if let filter = object["deviceAndAppManagementAssignmentFilterId"] as? String,
               !filter.isEmpty, filter != "00000000-0000-0000-0000-000000000000",
               ledger.item(target: target, resource: "assignmentfilters", id: filter) == nil {
                refusal = "An assignment with filter \(filter) is refused: only a filter this run created"
            }
        }
        return refusal
    }

    // MARK: Group and PreStage members

    /// A write to a group or PreStage never names members, and a group is
    /// never smart or dynamic: a test object scoped to a run’s group then
    /// still reaches no device. An empty member list is fine (a static
    /// group is created with one).
    private func membershipRefusal(_ request: LiveRequest, target: String, path: String) -> String? {
        guard request.method != "DELETE" else { return nil }
        let segments = path.split(separator: "/").map(String.init)
        let resources = segments.filter { Self.groupResources.contains($0) }
        guard !resources.isEmpty else { return nil }
        // a removal of members or scope only narrows (Jamf Pro’s
        // …/scope/delete-multiple)
        guard !segments.contains(where: { $0 == "delete-multiple" || $0 == "remove-multiple" }) else { return nil }
        if target.hasPrefix("intune:") {
            // POST groups/{id}/members/$ref, and any other change of members or owners
            if let index = segments.firstIndex(of: "groups"), segments.dropFirst(index + 1).contains(where: { $0 == "members" || $0 == "owners" }) {
                return "Adding members to a group is refused in a live check"
            }
        } else if resources.contains(where: { $0.contains("smart") }) {
            return "A smart group is refused in a live check: it can include real devices"
        }
        guard !request.body.isEmpty else { return nil }
        if let body = try? JSONSerialization.jsonObject(with: request.body) {
            var refusal: String?
            Self.visitObjects(in: body) { object in
                for (key, value) in object where refusal == nil {
                    let key = Ledger.normalized(key)
                    let memberKeys = target.hasPrefix("intune:") ? Self.graphMemberKeys : Self.jamfMemberKeys
                    if memberKeys.contains(key), Self.isNonEmpty(value) {
                        refusal = "A group or PreStage with members (“\(key)”) is refused in a live check"
                    } else if key == "grouptype" || key == "grouptypes" {
                        let types = (value as? [Any] ?? [value]).compactMap { ($0 as? String)?.lowercased() }
                        if types.contains(where: { $0 == "smart" || $0 == "dynamicmembership" }) {
                            refusal = "A smart or dynamic group is refused in a live check: it can include real devices"
                        }
                    } else if key == "issmart" || key == "smart" {
                        if (value as? Bool) == true || (value as? String)?.lowercased() == "true" {
                            refusal = "A smart group is refused in a live check: it can include real devices"
                        }
                    }
                }
            }
            return refusal
        }
        // neither JSON nor XML: names no members (a create still needs a
        // readable name with the run’s prefix, a change a ledger object)
        guard let document = try? XMLDocument(data: request.body, options: []), let root = document.rootElement() else {
            return nil
        }
        // Classic groups: <is_smart>, and members or criteria in their lists
        // (a `<size>` alone, as Jamf returns it, names no one)
        if (root.elements(forName: "is_smart").first?.stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased() == "true" {
            return "A smart group is refused in a live check: it can include real devices"
        }
        let members = "//computers/computer | //mobile_devices/mobile_device | //users/user | //criteria/criterion"
            + " | //computer_additions/computer | //mobile_device_additions/mobile_device"
        if let named = try? document.nodes(forXPath: members), !named.isEmpty {
            return "A group with members or criteria is refused in a live check"
        }
        return nil
    }

    /// The path segments (lowercased) of the group and PreStage resources
    /// of Jamf Pro, the Classic API, the Platform API, Jamf School and Graph.
    static let groupResources: Set<String> = [
        "computergroups", "mobiledevicegroups", "computer-groups", "mobile-device-groups", "static-groups",
        "smart-groups", "device-groups", "groups", "devicegroups", "smart-computer-groups", "static-computer-groups",
        "smart-mobile-device-groups", "static-mobile-device-groups", "computer-prestages", "mobile-device-prestages",
    ]

    /// Jamf Pro, Platform and PreStage JSON keys that name members (normalized).
    static let jamfMemberKeys: Set<String> = [
        "members", "assignments", "serialnumbers", "computers", "mobiledevices", "computerids",
        "mobiledeviceids", "deviceids", "criteria", "users",
    ]
    /// Graph keys that name a group’s members (normalized) or make it dynamic.
    static let graphMemberKeys: Set<String> = ["membersodatabind", "ownersodatabind", "membershiprule"]

    /// A value that names something: a non-empty list, object or text, a
    /// number other than 0, true. 0, false, null and empty name no one.
    static func isNonEmpty(_ value: Any) -> Bool {
        switch value {
        case let array as [Any]: !array.isEmpty
        case let object as [String: Any]: !object.isEmpty
        case let text as String: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let number as NSNumber: number.doubleValue != 0
        case is NSNull: false
        default: true
        }
    }

    // MARK: Jamf scopes

    /// Jamf writes (Classic XML, Jamf Pro and Platform JSON): no scope to
    /// all computers, all mobile devices or all users, and every group in a
    /// scope or `deviceGroups` list is a group this run created. Exclusions
    /// and limitations only narrow a scope and aren’t checked.
    private func jamfScopeRefusal(_ request: LiveRequest, target: String) -> String? {
        guard !request.body.isEmpty else { return nil }
        if let body = try? JSONSerialization.jsonObject(with: request.body) {
            var refusal: String?
            Self.visitObjects(in: body) { object in
                for (key, value) in object where refusal == nil {
                    let key = Ledger.normalized(key)
                    if Self.allTargetKeys.contains(key) {
                        if (value as? Bool) == true || (value as? String)?.lowercased() == "true" {
                            refusal = "A scope to everyone (“\(key)”) is refused"
                        }
                    } else if Self.groupListKeys.contains(key) {
                        // IDs, or objects carrying one (`[{"id": 5}]`).
                        let ids = (value as? [Any] ?? [value]).compactMap { element -> String? in
                            let id = (element as? [String: Any])?["id"] ?? element
                            return (id as? String) ?? (id as? NSNumber)?.stringValue
                        }
                        if let other = ids.first(where: { !isRunGroup(target: target, id: $0) }) {
                            refusal = "A scope with group \(other) is refused: only a group this run created"
                        }
                    }
                }
            }
            return refusal
        }
        guard let document = try? XMLDocument(data: request.body, options: []),
              let scopes = try? document.nodes(forXPath: "//scope") as? [XMLElement] else {
            return String(decoding: request.body, as: UTF8.self).contains("<scope") ? "A scope that can’t be read is refused" : nil
        }
        for scope in scopes {
            for child in scope.children ?? [] where ["exclusions", "limitations", "limit_to_users"].contains(child.name ?? "") {
                child.detach()
            }
            for key in ["all_computers", "all_mobile_devices", "all_jss_users"] {
                if (scope.elements(forName: key).first?.stringValue ?? "").trimmingCharacters(in: .whitespaces).lowercased() == "true" {
                    return "A scope to everyone (“\(key)”) is refused"
                }
            }
            // Every object a scope names: an element holding an <id> or <name>.
            let named = ((try? scope.nodes(forXPath: ".//*[id or name]")) as? [XMLElement]) ?? []
            for object in named {
                let kind = object.name ?? ""
                guard kind == "computer_group" || kind == "mobile_device_group" else {
                    return "A scope naming a \(kind) is refused: only groups this run created"
                }
                let id = object.elements(forName: "id").first?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
                guard !id.isEmpty, isRunGroup(target: target, id: id, family: GroupFamily(scopeElement: kind)) else {
                    return "A scope with \(kind) \(id.isEmpty ? "(by name)" : id) is refused: only a group this run created"
                }
            }
        }
        return nil
    }

    static let allTargetKeys: Set<String> = ["allcomputers", "allmobiledevices", "alljssusers", "allusers", "alldevices"]
    static let groupListKeys: Set<String> = [
        "devicegroups", "devicegroupids", "computergroups", "computergroupids", "computergroupid",
        "mobiledevicegroups", "mobiledevicegroupids", "mobiledevicegroupid",
        // 2.0.0: an App Installer’s smart group, and other single-group keys
        "smartgroup", "smartgroupid", "groupid", "targetgroupid", "targetgroup", "staticgroupid", "scopegroupid",
    ]

    /// A group (of any API) this run created and hasn’t removed. With
    /// `family` (2.0.0: a Classic scope’s `computer_group` or
    /// `mobile_device_group`), only a group of that family: computer and
    /// mobile device groups are numbered separately.
    private func isRunGroup(target: String, id: String, family: GroupFamily? = nil) -> Bool {
        ledger.items.contains { item in
            guard item.target == target.lowercased(), !item.fromSweep, !item.removed else { return false }
            let keys = [item.resource + "/" + item.id.lowercased()] + item.aliases
            return keys.contains { key in
                guard key.hasSuffix("groups/\(id.lowercased())") else { return false }
                return family.map { $0.matches(key) } ?? true
            }
        }
    }

    /// Which devices a group holds, read from its ledger key.
    enum GroupFamily {
        case computer, mobileDevice

        init?(scopeElement name: String) {
            switch name {
            case "computer_group": self = .computer
            case "mobile_device_group": self = .mobileDevice
            default: return nil
            }
        }

        /// A key of the other family is refused; a key that names no
        /// family (Platform device groups, Graph groups) isn’t a Jamf Pro
        /// group of either, and is refused too.
        func matches(_ key: String) -> Bool {
            let mobile = key.contains("mobiledevice")
            let computer = key.contains("computer")
            return self == .mobileDevice ? mobile : computer && !mobile
        }
    }

    /// Calls `visit` for every JSON object in `value`, nested ones included.
    static func visitObjects(in value: Any, _ visit: ([String: Any]) -> Void) {
        if let object = value as? [String: Any] {
            visit(object)
            for child in object.values { visitObjects(in: child, visit) }
        } else if let array = value as? [Any] {
            for child in array { visitObjects(in: child, visit) }
        }
    }

    /// `…/directory/deletedItems/{id}`: the ID, else nil.
    static func deletedItemID(_ path: String) -> String? {
        let segments = path.split(separator: "/").map(String.init)
        guard let index = segments.firstIndex(where: { $0.lowercased() == "deleteditems" }),
              index > 0, segments[index - 1].lowercased() == "directory", index + 1 < segments.count
        else { return nil }
        return segments[index + 1]
    }

    // MARK: Request parsing

    static let jamfSignInPaths: Set<String> = [
        "/api/oauth/token", "/api/v1/auth/token", "/api/v1/auth/invalidate-token", "/api/v1/auth/keep-alive",
    ]

    static func isApple(_ service: AllowList.Service) -> Bool {
        service == .appleBusinessManager || service == .appleSchoolManager
    }

    /// The target of every request to a public host.
    static func publicTarget(_ host: String) -> String { "public:\(host)" }

    /// A public host gets a GET only, without a body, credentials, cookies
    /// or any header that could carry them.
    static func decidePublic(_ request: LiveRequest, host: String) -> LiveDecision {
        guard request.method == "GET" else {
            return .refuse("\(host) is a public source: only GET is sent, \(request.method) refused")
        }
        guard request.body.isEmpty else {
            return .refuse("\(host) is a public source: a request with a body is refused")
        }
        guard request.url.user == nil, request.url.password == nil else {
            return .refuse("\(host) is a public source: an address with credentials is refused")
        }
        let credentialHeaders: Set<String> = ["authorization", "proxy-authorization", "cookie", "cookie2"]
        // compared without dashes and underscores: api-key, api_key and apikey alike
        let credentialWords = ["token", "secret", "apikey", "password", "session", "auth", "credential"]
        func carriesCredential(_ name: String) -> Bool {
            let plain = name.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
            return credentialWords.contains { plain.contains($0) }
        }
        if let name = request.headers.keys.first(where: { credentialHeaders.contains($0) || carriesCredential($0) }) {
            return .refuse("\(host) is a public source: a request with a \(name) header is refused")
        }
        let query = (URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { $0.name.lowercased() }
        if let name = query.first(where: { carriesCredential($0) || ["key", "sig", "signature"].contains($0) }) {
            return .refuse("\(host) is a public source: a query with \(name) is refused")
        }
        return .allow(.init(kind: .read, role: "public", target: publicTarget(host), resource: nil, id: nil))
    }

    /// Hosts whose requests carry credentials, never public: Jamf’s
    /// gateway and Jamf Cloud, Microsoft’s and Apple’s sign-in and APIs,
    /// Azure Storage.
    static func isCredentialHost(_ host: String) -> Bool {
        platformRegion(host: host) != nil || host.hasSuffix(".jamfcloud.com") || host == "jamfcloud.com"
            || ["login.microsoftonline.com", "graph.microsoft.com", "account.apple.com",
                "api-business.apple.com", "api-school.apple.com"].contains(host)
            || isAzureStorage(host)
    }

    /// `us`, `eu`, `apac` for `<region>.api.jamfcloud.com`.
    static func platformRegion(host: String) -> String? {
        let parts = host.split(separator: ".")
        guard parts.count == 4, parts[1] == "api", parts[2] == "jamfcloud", parts[3] == "com" else { return nil }
        return String(parts[0])
    }

    static func isDeviceCommand(_ path: String, method: String) -> Bool {
        // Also refused on a device the run created: erase, unmanage
        // and remove-MDM-profile are actions on a device record, not changes
        // to a test object, and Platform device actions likewise.
        let markers = ["mdm-commands", "mdmcommands", "computercommands", "mobiledevicecommands",
                       "/commands", "remote-lock", "erase-device", "redeploy", "managed-software-updates/plans",
                       "/erase", "/unmanage", "remove-mdm-profile", "device-actions/",
                       "blank-push", "renew-profile"]
        if markers.contains(where: path.contains) { return true }
        let segments = path.split(separator: "/").map(String.init)
        // Jamf Pro DDM sync: …/ddm/{id}/sync
        if let ddm = segments.firstIndex(of: "ddm"), segments.last == "sync", segments.count > ddm + 2 { return true }
        // Jamf School: …/devices/{udid}/refresh|restart|wipe|unenroll|…
        if let devices = segments.firstIndex(of: "devices"), devices + 2 < segments.count,
           jamfSchoolActions.contains(segments[devices + 2]) { return true }
        // Graph: any change to a managed device, its actions (POST
        // …/managedDevices/{id}/<action>) and Delete Record (DELETE …/managedDevices/{id}).
        return path.contains("manageddevices")
    }

    /// The report’s words for a refused Apple Business device command (1.17.0).
    static let appleCommandRefusal = "Apple Business device commands are never run"
    /// The report’s words for a refused Lost Mode command (1.17.0).
    static let lostModeRefusal = "Lost Mode is never sent in a live check"

    /// Enable or Disable Lost Mode or Play Lost Mode Sound, on any product:
    /// in the path (Jamf Pro’s Classic command by name, Jamf School’s
    /// `lostmode`, Graph’s actions) or in the body (the Classic command’s
    /// XML, a `v2/mdm/commands` command type) (1.17.0).
    static func isLostModeCommand(_ path: String, body: Data) -> Bool {
        func squeezed(_ text: String) -> String {
            text.lowercased().filter { $0 != "_" && $0 != "-" && $0 != " " }
        }
        if squeezed(path).contains("lostmode") { return true }
        guard !body.isEmpty, let text = String(data: body.prefix(64 * 1024), encoding: .utf8) else { return false }
        return squeezed(text).contains("lostmode")
    }

    static let jamfSchoolActions: Set<String> = [
        "refresh", "restart", "wipe", "unenroll", "shutdown", "lock", "clearpasscode", "lostmode", "clearactivationlock",
    ]

    /// Device secrets, refused on every tenant whatever the method:
    /// reading them is never part of a check, and Jamf Pro rotates a local
    /// admin password once it has been viewed.
    static func isSecretRead(_ path: String) -> Bool {
        let markers = ["/filevault", "view-recovery-lock-password", "view-device-lock-pin",
                       // Activation Lock bypass codes (Jamf, Graph)
                       "activationlockbypass", "activation-lock-bypass", "activation_lock_bypass",
                       // Graph: a Mac’s FileVault key, BitLocker keys, Windows LAPS
                       "getfilevaultkey", "bitlocker/recoverykeys", "devicelocalcredentials"]
        if markers.contains(where: path.contains) { return true }
        // A mobile device’s own detail (…/mobile-devices/{id}/detail) carries
        // its unlock token; the detail list (…/mobile-devices/detail) doesn’t
        let segments = path.split(separator: "/")
        if let index = segments.firstIndex(of: "mobile-devices"), index + 2 < segments.count,
           segments[index + 2] == "detail", segments[index + 1] != "detail" {
            return true
        }
        // Jamf Pro LAPS: …/local-admin-password/{id}/account/{user}[/{guid}]/password.
        // Its settings and account list hold no password and stay readable.
        return path.contains("local-admin-password/") && path.hasSuffix("/password")
    }

    /// Graph’s `$select=activationLockBypassCode` on a device read.
    static func selectsSecret(_ url: URL) -> Bool {
        (url.query(percentEncoded: false) ?? "").lowercased().contains("activationlockbypass")
    }

    struct ObjectReference: Equatable {
        var resource: String?
        var id: String?
        /// Classic’s `…/id/0`: a create.
        var isClassicCreate = false
    }

    /// The object a path is about: the first ID-like segment and the type
    /// before it (`/api/v1/categories/12/history` → categories 12;
    /// `/JSSResource/scripts/id/7` → scripts 7; `/blueprints/v1/blueprints`
    /// → blueprints, no ID). Classic’s `…/name/{name}` names an object by its
    /// name: as a create it’s checked like `…/id/0`; otherwise the name stands
    /// in for an ID, which no ledger object has.
    ///
    /// Jamf Pro’s `static-groups` and `smart-groups` sit under their family
    /// (2.0.0): `computer-groups/static-groups/7` and
    /// `mobile-device-groups/static-groups/7` are different objects, so the
    /// type keeps the family (`computer-groups/static-groups`).
    static func objectReference(_ path: String) -> ObjectReference {
        let segments = path.split(separator: "/").map(String.init)
        var previous: String?
        var family: String?
        func qualified(_ resource: String?) -> String? {
            guard let resource, Self.familyQualifiedResources.contains(resource.lowercased()), let family else { return resource }
            return "\(family)/\(resource)"
        }
        for (index, segment) in segments.enumerated() {
            if segment.lowercased() == "id", index + 1 < segments.count, isID(segments[index + 1]) {
                let id = segments[index + 1]
                return ObjectReference(resource: qualified(previous), id: id, isClassicCreate: id == "0")
            }
            if segment.lowercased() == "name", previous != nil, index + 1 < segments.count {
                return ObjectReference(resource: qualified(previous), id: "name:\(segments[index + 1])", isClassicCreate: true)
            }
            if isID(segment) {
                return ObjectReference(resource: qualified(previous), id: segment)
            }
            if !isVersion(segment) {
                family = previous
                previous = segment
            }
        }
        // A collection: its type is the last segment that isn’t a version.
        return ObjectReference(resource: qualified(previous), id: nil)
    }

    /// Types numbered per family, named with the segment before them.
    static let familyQualifiedResources: Set<String> = ["static-groups", "smart-groups"]

    static func isVersion(_ segment: String) -> Bool {
        segment.count >= 2 && segment.first == "v" && segment.dropFirst().allSatisfy(\.isNumber)
            || segment == "beta" || segment == "v1.0"
    }

    static func isID(_ segment: String) -> Bool {
        if !segment.isEmpty && segment.allSatisfy(\.isNumber) { return true }
        return UUID(uuidString: segment) != nil
    }

    /// The new object’s name: JSON `name` or `displayName` at the top level
    /// (or Jamf’s `general.name`), or the first `<name>` in Classic XML.
    static func objectName(in body: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let name = object["name"] as? String { return name }
            if let name = object["displayName"] as? String { return name }
            if let general = object["general"] as? [String: Any], let name = general["name"] as? String { return name }
            return nil
        }
        guard let text = String(data: body, encoding: .utf8),
              let start = text.range(of: "<name>"),
              let end = text.range(of: "</name>", range: start.upperBound..<text.endIndex)
        else { return nil }
        return String(text[start.upperBound..<end.lowerBound])
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    /// The ID of a created object in a response: JSON `id`, or Classic’s `<id>`.
    static func createdID(in body: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let id = object["id"] as? String { return id }
            if let id = object["id"] as? NSNumber { return id.stringValue }
            return nil
        }
        guard let text = String(data: body, encoding: .utf8),
              let start = text.range(of: "<id>"),
              let end = text.range(of: "</id>", range: start.upperBound..<text.endIndex)
        else { return nil }
        let id = text[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespaces)
        return id.isEmpty ? nil : id
    }

    static func bearer(_ header: String?) -> String? {
        guard let header, header.lowercased().hasPrefix("bearer ") else { return nil }
        return String(header.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespaces)
    }

    /// The `tid` claim of a bearer JWT, lowercased.
    static func bearerTenantID(_ header: String?) -> String? {
        guard let token = bearer(header) else { return nil }
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tenant = claims["tid"] as? String
        else { return nil }
        return tenant.lowercased()
    }

    static func formValue(_ name: String, in body: Data) -> String? {
        guard let text = String(data: body, encoding: .utf8) else { return nil }
        var components = URLComponents()
        components.percentEncodedQuery = text.replacingOccurrences(of: "+", with: "%20")
        return components.queryItems?.first { $0.name == name }?.value
    }
}
