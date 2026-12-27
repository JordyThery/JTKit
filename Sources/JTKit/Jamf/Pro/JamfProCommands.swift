import Foundation

// Sending MDM commands to Jamf Pro, and deleting device records. Each
// command goes where Jamf Pro carries it:
// - Lock, Restart, Shut Down: `v2/mdm/commands`, one request per kind of
//   device. Over the Platform API, Restart and Shut Down of a mobile device
//   use its device actions instead, after looking the device up by serial;
//   a Mac’s (1.15.0) stay on `v2/mdm/commands`, which the gateway carries
//   (`pro/v2/mdm/commands`, `device-actions:execute`).
// - Wipe, Remove MDM Profile, Redeploy Framework: one request per device.
// - Renew MDM Profile, Blank Push: one request for all, which can answer
//   success and still name devices it didn’t process.
// - Clear Passcode: the unlock token is read per device, then sent.
// - Update Inventory: the Classic API’s mobile device command.
// - Lost Mode (1.17.0; 1.17.1: `v2/mdm/commands`, directly and through
//   the Platform API’s `/pro`), one request per device. Enable Lost Mode’s
//   message, phone number and footnote are in a body that is never
//   recorded. The device’s location is never asked for (`DeviceLocation`
//   isn’t sent, and no location field is read).
//
// Commands are never repeated after a server error (they are writes); only a
// 429 is retried, when nothing was done. The requests that carry a PIN or an
// unlock token are never recorded with their contents (`SensitiveRequests`).

extension JamfPlatform.Client {
    /// Sends a command to the devices it applies to.
    ///
    /// - Parameter approval: the answered confirmation, from
    ///   `MDMCommand.Confirmation.approve(...)`; it carries the PIN of Lock
    ///   and Wipe Computer. Required for a command that can’t be undone or
    ///   takes a PIN (`needsApproval(on:)`), and then for exactly this
    ///   command on Jamf Pro and the devices that receive it.
    /// - Parameter notifyingUser: Restart Computer only (1.15.0): the Mac’s
    ///   user is asked to restart instead (Apple’s `NotifyUser`, macOS 11.4
    ///   and later). Off by default; ignored by every other command.
    /// - Lost Mode (1.17.0): the approval must be made with this client’s
    ///   `commandDestination`, carries Enable Lost Mode’s text, and is used
    ///   once.
    /// - Returns: what became of the command on each device, in the order given.
    /// - Throws: `MDMCommand.Refusal` when nothing is sent at all (no or
    ///   another approval, not over the Platform API, no PIN, no device with
    ///   what the address needs). Stopped during a wait, it returns what was
    ///   sent, the rest `.skipped(.stopped)` (1.3.2).
    public func send(_ command: MDMCommand, to targets: [MDMCommand.Target],
                     approval: MDMCommand.Confirmation.Approval?, notifyingUser: Bool = false) async throws -> MDMCommand.Result {
        let receiving = command.plan(for: targets, on: .jamfPro, overPlatformAPI: server == .platformAPI).receiving
        try command.check(approval, on: .jamfPro, receiving: receiving.count, destination: commandDestination)
        return try await sendCommand(command, to: targets, pin: approval?.pin, notifyingUser: notifyingUser && command.canNotifyUser,
                                     parameters: approval?.parameters ?? MDMCommand.Parameters())
    }

    /// This connection, for a command’s confirmation (1.17.0): an approval
    /// given for another Jamf Pro or Platform API connection is refused.
    public nonisolated var commandDestination: MDMCommand.Destination {
        let scopeKey = switch scope {
        case .environment(let id): "environment:\(id.lowercased())"
        case .legacyTenant(let id): "tenant:\(id.lowercased())"
        case .organization: "organization"
        }
        return MDMCommand.Destination("jamf|\(baseURL.absoluteString.lowercased())|\(scopeKey)")
    }

    private func sendCommand(_ command: MDMCommand, to targets: [MDMCommand.Target], pin: String?,
                             notifyingUser: Bool, parameters: MDMCommand.Parameters) async throws -> MDMCommand.Result {
        let overPlatformAPI = server == .platformAPI
        if overPlatformAPI && !command.worksOverPlatformAPI {
            throw MDMCommand.Refusal(MDMCommand.unavailableOverPlatformAPI(command))
        }
        if command.needsPIN(on: .jamfPro), !MDMCommand.Confirmation.isValidPIN(pin ?? "") {
            throw MDMCommand.Refusal("Enter a \(MDMCommand.Confirmation.pinLength)-digit PIN.")
        }
        let plan = command.plan(for: targets, on: .jamfPro, overPlatformAPI: overPlatformAPI)
        if plan.receiving.isEmpty && !plan.applicable.isEmpty {
            switch command {
            case .renewProfile: throw MDMCommand.Refusal("No device UDIDs are known, so the MDM profile can’t be renewed.")
            case .blankPush: throw MDMCommand.Refusal("No management IDs are known, so a blank push can’t be sent. Run a fresh lookup first.")
            default: break
            }
        }

        var run = CommandRun(targets: targets, command: command.title, product: .jamfPro)
        for skip in plan.skipped { run.set(skip.target, .skipped(skip.reason)) }

        // Stopped during a wait: what was sent stays sent, a request canceled
        // on its way "may have been sent", the rest is "not sent, stopped",
        // never thrown away as a whole.
        do {
            try await sendEach(command, plan.receiving, pin: pin, notifyingUser: notifyingUser,
                               overPlatformAPI: overPlatformAPI, parameters: parameters, &run)
        } catch is CancellationError {
            run.stopRemaining()
        }
        return run.result
    }

    private func sendEach(_ command: MDMCommand, _ receiving: [MDMCommand.Target], pin: String?, notifyingUser: Bool,
                          overPlatformAPI: Bool, parameters: MDMCommand.Parameters, _ run: inout CommandRun) async throws {
        switch command {
        case .enableLostMode, .disableLostMode, .playLostModeSound:
            for target in receiving {
                // canceled in flight: Jamf Pro may have queued it, so it is
                // never reported as not sent (`CommandRun.each`)
                try await run.each(target) {
                    try await lostMode(command, target, parameters: parameters)
                    return .sent
                }
            }
        case .deleteRecord:
            // not a Jamf Pro command: every device was skipped above
            break
        case .renewProfile:
            try await renewProfile(receiving, &run)
        case .blankPush:
            try await blankPush(receiving, &run)
        case .clearPasscode:
            for target in receiving {
                try await run.each(target) {
                    guard let token = try await unlockToken(mobileDeviceID: target.recordID) else {
                        return .failed("no escrowed unlock token in Jamf Pro for this device, so the passcode can’t be cleared.")
                    }
                    try await modernCommand(["commandType": "CLEAR_PASSCODE", "unlockToken": token],
                                            managementIDs: [target.managementID ?? ""], privilege: command.privilege(for: .mobileDevice))
                    return .sent
                }
            }
        case .restartMobile where overPlatformAPI, .shutDownMobile where overPlatformAPI:
            for target in receiving {
                try await run.each(target) {
                    do {
                        guard let device = try await device(serial: target.serial) else {
                            return .failed("not in the platform device inventory.")
                        }
                        if command == .restartMobile {
                            try await restart(deviceID: device.id)
                        } else {
                            try await shutDown(deviceID: device.id)
                        }
                        return .sent
                    } catch let mismatch as JamfPlatform.DeviceMismatch {
                        return .failed("\(mismatch.localizedDescription) No command was sent.")
                    }
                }
            }
        case .wipeComputer, .wipeMobile, .unmanage, .redeployFramework, .updateInventory:
            for target in receiving {
                try await run.each(target) {
                    try await perDevice(command, target, pin: pin)
                    return .sent
                }
            }
        case .lockComputer, .lockMobile, .restartMobile, .shutDownMobile, .restartComputer, .shutDownComputer:
            for kind in [MDMCommand.DeviceKind.computer, .mobileDevice] {
                let batch = receiving.filter { $0.kind == kind }
                guard !batch.isEmpty else { continue }
                var data: [String: any Sendable] = ["commandType": Self.commandType(command)]
                if command == .lockComputer, let pin { data["pin"] = pin }
                // sent only when asked: without it the Mac restarts at once
                if command == .restartComputer && notifyingUser { data["notifyUser"] = true }
                do {
                    try await run.batch(batch) {
                        try await modernCommand(data, managementIDs: batch.compactMap(\.managementID),
                                                privilege: command.privilege(for: kind))
                    }
                    for target in batch { run.set(target, .sent) }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    for target in batch { run.set(target, .failed(error.localizedDescription)) }
                }
            }
        }
    }

    /// Deletes a computer’s record (`v4/computers-inventory/{id}`). Can’t be
    /// undone. Needs “Delete Computers”.
    ///
    /// - Parameters:
    ///   - approval: the answered confirmation (2.0.0), made with
    ///     `confirming(.deleteJamfProRecords, destination: commandDestination)`.
    ///     It covers `deviceCount` records, each once.
    ///   - underTests: refused under tests (2.0.0), except on a demo session;
    ///     `.allowed` for a mock server or a live check’s guarded network.
    /// - Throws: `MDMCommand.Refusal` without a matching approval, and
    ///   `TestRun.Refusal` under tests; nothing is sent.
    public func deleteComputer(id: String, approval: MDMCommand.Confirmation.Approval?,
                               underTests: TestRun.CommandPolicy = .refusedUnderTests()) async throws {
        try checkRecordDelete("computer", id: id, approval: approval, underTests: underTests)
        _ = try await send(HTTPRequest(method: "DELETE", path: "pro/v4/computers-inventory/\(JamfPlatform.pathSegment(id))",
                                       repeating: .safeNotFoundIsDone),
                           privilege: .deleteComputers)
    }

    /// Deletes a mobile device’s record, through the Classic API (Jamf Pro
    /// has no other way). Can’t be undone. Needs “Delete Mobile Devices”.
    /// Approval and refusal under tests as `deleteComputer(id:approval:underTests:)`.
    public func deleteMobileDevice(id: String, approval: MDMCommand.Confirmation.Approval?,
                                   underTests: TestRun.CommandPolicy = .refusedUnderTests()) async throws {
        try checkRecordDelete("mobile device", id: id, approval: approval, underTests: underTests)
        _ = try await send(HTTPRequest(method: "DELETE", path: JamfClassic.path("mobiledevices", id: id),
                                       accept: "application/json", repeating: .safeNotFoundIsDone),
                           privilege: .deleteMobileDevices)
    }

    private func checkRecordDelete(_ kind: String, id: String, approval: MDMCommand.Confirmation.Approval?,
                                   underTests: TestRun.CommandPolicy) throws {
        if underTests.refuses && !isDemoSession {
            underTests.log?.record("Jamf Pro Delete Record (\(kind)): DELETE \(baseURL.host() ?? "")")
            throw TestRun.Refusal(TestRun.CommandPolicy.recordRefusal)
        }
        try MDMCommand.ConfirmedAction.deleteJamfProRecords.check(approval, destination: commandDestination,
                                                                  item: "\(kind):\(id)")
    }

    // MARK: Private

    /// One Lost Mode command to one mobile device, through `v2/mdm/commands`
    /// (1.17.1; Jamf Pro 11.28.0 removed Disable Lost Mode from the Classic
    /// API, which answers “Invalid command”). Enable Lost Mode’s request is
    /// recorded without contents; Jamf’s enforcement and sound options stay
    /// at Jamf’s defaults.
    private func lostMode(_ command: MDMCommand, _ target: MDMCommand.Target, parameters: MDMCommand.Parameters) async throws {
        let body = try Self.lostModeBody(command, managementID: target.managementID ?? "", parameters: parameters)
        _ = try await send(HTTPRequest(method: "POST", path: "pro/v2/mdm/commands", body: body,
                                       withholdsContents: command == .enableLostMode),
                           privileges: command.privileges(for: .mobileDevice))
    }

    /// A Lost Mode command being sent (`v2/mdm/commands`).
    static func isLostModeSend(_ request: URLRequest) -> Bool {
        request.httpMethod == "POST" && (request.url?.path ?? "").hasSuffix("/v2/mdm/commands")
    }

    /// The `v2/mdm/commands` body of a Lost Mode command for one device.
    /// Enable Lost Mode takes a message, a phone number or both (Jamf
    /// requires one) and an optional footnote (`lostModeMessage`,
    /// `lostModePhone`, `lostModeFootnote`); the others take nothing.
    static func lostModeBody(_ command: MDMCommand, managementID: String, parameters: MDMCommand.Parameters) throws -> Data {
        var data: [String: String]
        switch command {
        case .enableLostMode:
            let kept = parameters.kept(for: .enableLostMode, on: .jamfPro)
            guard !kept.message.isEmpty || !kept.phoneNumber.isEmpty else {
                throw MDMCommand.Refusal("Enter a message, a phone number or both.")
            }
            data = ["commandType": "ENABLE_LOST_MODE"]
            if !kept.message.isEmpty { data["lostModeMessage"] = kept.message }
            if !kept.phoneNumber.isEmpty { data["lostModePhone"] = kept.phoneNumber }
            if !kept.footnote.isEmpty { data["lostModeFootnote"] = kept.footnote }
        case .disableLostMode: data = ["commandType": "DISABLE_LOST_MODE"]
        default: data = ["commandType": "PLAY_LOST_MODE_SOUND"]
        }
        return try JSONSerialization.data(withJSONObject: [
            "clientData": [["managementId": managementID]],
            "commandData": data,
        ] as [String: Any], options: [.sortedKeys])
    }

    private static func commandType(_ command: MDMCommand) -> String {
        switch command {
        case .lockComputer, .lockMobile: "DEVICE_LOCK"
        case .restartMobile, .restartComputer: "RESTART_DEVICE"
        default: "SHUT_DOWN_DEVICE"
        }
    }

    private func perDevice(_ command: MDMCommand, _ target: MDMCommand.Target, pin: String?) async throws {
        let id = JamfPlatform.pathSegment(target.recordID)
        let privileges = command.privileges(for: target.kind)
        let request: HTTPRequest
        switch (command, target.kind) {
        case (.wipeComputer, _):
            request = HTTPRequest(method: "POST", path: "pro/v4/computers-inventory/\(id)/erase",
                                  body: try JSONSerialization.data(withJSONObject: pin.map { ["pin": $0] } ?? [:]))
        case (.wipeMobile, _):
            request = HTTPRequest(method: "POST", path: "pro/v2/mobile-devices/\(id)/erase",
                                  body: try JSONSerialization.data(withJSONObject: [String: String]()))
        case (.unmanage, .computer):
            request = HTTPRequest(method: "POST", path: "pro/v4/computers-inventory/\(id)/remove-mdm-profile")
        case (.unmanage, .mobileDevice):
            request = HTTPRequest(method: "POST", path: "pro/v2/mobile-devices/\(id)/unmanage")
        case (.redeployFramework, _):
            // both privileges come from `privileges(for:)`
            request = HTTPRequest(method: "POST", path: "pro/v1/jamf-management-framework/redeploy/\(id)")
        default:
            // Update Inventory: the one command still on the Classic API
            request = HTTPRequest(method: "POST", path: "proclassic/mobiledevicecommands/command/UpdateInventory/id/\(id)",
                                  accept: "application/json")
        }
        _ = try await send(request, privileges: privileges)
    }

    /// `v2/mdm/commands`. Jamf Pro’s API description names only “View MDM
    /// command information in Jamf Pro API” for it; Jamf Pro also checks the
    /// command’s own privilege, so a refusal names both.
    private func modernCommand(_ data: [String: any Sendable], managementIDs: [String], privilege: JamfPro.Privilege) async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "clientData": managementIDs.map { ["managementId": $0] },
            "commandData": data,
        ] as [String: Any])
        let privileges = privilege == .viewMDMCommandInformation ? [privilege] : [.viewMDMCommandInformation, privilege]
        _ = try await send(HTTPRequest(method: "POST", path: "pro/v2/mdm/commands", body: body), privileges: privileges)
    }

    /// Read when the command is sent, never during a lookup; the call is
    /// recorded without contents.
    private func unlockToken(mobileDeviceID id: String) async throws -> String? {
        struct Detail: Decodable {
            let ios, tvos, watchos, visionos: OS?
            struct OS: Decodable { let unlockToken: String? }
        }
        let response = try await send(HTTPRequest(path: "pro/v2/mobile-devices/\(JamfPlatform.pathSegment(id))/detail"),
                                              privilege: .readMobileDevices)
        guard let detail = try? JSONDecoder().decode(Detail.self, from: response.data) else {
            throw failure(JamfPlatform.APIError(.invalidResponse("The mobile device detail couldn’t be read.")))
        }
        return [detail.ios, detail.tvos, detail.watchos, detail.visionos].compactMap { $0?.unlockToken }.first { !$0.isEmpty }
    }

    /// One request for every UDID; Jamf Pro answers 200 even when it renewed
    /// nothing, naming the UDIDs it skipped.
    private func renewProfile(_ receiving: [MDMCommand.Target], _ run: inout CommandRun) async throws {
        guard !receiving.isEmpty else { return }
        struct Answer: Decodable {
            let udidsNotProcessed: Wrapper?
            struct Wrapper: Decodable { let udids: [String]? }
        }
        do {
            let body = try JSONSerialization.data(withJSONObject: ["udids": receiving.compactMap(\.udid)])
            var answer: HTTPResponse?
            try await run.batch(receiving) {
                answer = try await send(HTTPRequest(method: "POST", path: "pro/v1/mdm/renew-profile", body: body),
                                        privilege: .sendRenewMDMProfileCommand)
            }
            guard let response = answer else { return }
            let skipped = Set(((try? JSONDecoder().decode(Answer.self, from: response.data))?.udidsNotProcessed?.udids ?? [])
                .map { $0.lowercased() })
            for target in receiving {
                run.set(target, skipped.contains((target.udid ?? "").lowercased()) ? .notProcessed : .sent)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            for target in receiving { run.set(target, .failed(error.localizedDescription)) }
        }
    }

    /// As the Jamf Pro web interface does it: a DDM sync per device (the entry
    /// in the management history), a DeviceInformation query for devices that
    /// refuse it, then the blank push itself, which names the devices it
    /// couldn’t reach.
    private func blankPush(_ receiving: [MDMCommand.Target], _ run: inout CommandRun) async throws {
        guard !receiving.isEmpty else { return }
        let managementIDs = receiving.compactMap(\.managementID)
        var fallback = [String]()
        var syncErrors = [String]()
        for id in managementIDs {
            do {
                try await run.batch(receiving, settlesUnconfirmed: false) {
                    _ = try await send(HTTPRequest(method: "POST", path: "pro/v1/ddm/\(JamfPlatform.pathSegment(id))/sync"),
                                       privilege: .sendDeclarativeManagementCommand)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                fallback.append(id)
                syncErrors.append(error.localizedDescription)
            }
        }
        var warning: String?
        if !fallback.isEmpty {
            do {
                try await run.batch(receiving, settlesUnconfirmed: false) {
                    try await modernCommand(["commandType": "DEVICE_INFORMATION", "queries": ["DeviceName"]],
                                            managementIDs: fallback, privilege: .viewMDMCommandInformation)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                warning = "The blank push was sent, but no visible command could be queued with it: \(syncErrors.first ?? ""); fallback DeviceInformation also failed: \(error.localizedDescription)"
            }
        }
        struct Answer: Decodable { let errorUuids: [String]? }
        do {
            let body = try JSONSerialization.data(withJSONObject: ["clientManagementIds": managementIDs])
            var answer: HTTPResponse?
            try await run.batch(receiving) {
                answer = try await send(HTTPRequest(method: "POST", path: "pro/v2/mdm/blank-push", body: body),
                                        privilege: .viewMDMCommandInformation)
            }
            guard let response = answer else { return }
            let failed = Set(((try? JSONDecoder().decode(Answer.self, from: response.data))?.errorUuids ?? []).map { $0.lowercased() })
            for target in receiving {
                run.set(target, failed.contains((target.managementID ?? "").lowercased()) ? .notProcessed : .sent)
            }
            run.warning = warning
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            for target in receiving { run.set(target, .failed(error.localizedDescription)) }
        }
    }
}

/// The outcomes of one command being sent, in the order the targets came.
nonisolated struct CommandRun {
    private var targets: [MDMCommand.Target]
    private var outcomes: [MDMCommand.Outcome?]
    /// The product’s own line for an outcome (`DeviceOutcome.detail`).
    private var details: [String?]
    private let command: String
    /// Names the server in "didn’t confirm the command" (2.0.0).
    private let product: MDMCommand.Product
    var warning: String?

    init(targets: [MDMCommand.Target], command: String, product: MDMCommand.Product) {
        self.targets = targets
        outcomes = Array(repeating: nil, count: targets.count)
        details = Array(repeating: nil, count: targets.count)
        self.command = command
        self.product = product
    }

    /// A request that changes something, for `RequestDispatch`: anything but
    /// a read or a sign-in (whose path ends in `token`).
    static func isCommandWrite(_ request: URLRequest) -> Bool {
        let method = (request.httpMethod ?? "GET").uppercased()
        guard method != "GET", method != "HEAD" else { return false }
        return !(request.url?.path ?? "").lowercased().hasSuffix("token")
    }

    /// Runs one request for several devices (2.0.0). Canceled while a write
    /// was on its way, every one of them "may have been sent": `.unconfirmed`
    /// (2.3.0; a failure before) with `MDMCommand.unconfirmedMessage(on:)`,
    /// never `.skipped(.stopped)`.
    ///
    /// A write that reached the server and ended in a 5xx, a timeout or a
    /// dropped connection (2.1.0) may also have been carried out: with
    /// `settlesUnconfirmed`, every device of the batch gets
    /// `MDMCommand.unconfirmedMessage(on:detail:)` before the error goes up
    /// (the caller’s own failure then doesn’t replace it). Off for the
    /// preparatory requests of a blank push, whose failure isn’t the
    /// command’s outcome.
    mutating func batch(_ batch: [MDMCommand.Target], settlesUnconfirmed: Bool = true,
                        _ body: () async throws -> Void) async throws {
        let dispatch = RequestDispatch(matching: Self.isCommandWrite)
        do {
            try await RequestDispatch.$current.withValue(dispatch) { try await body() }
        } catch is CancellationError {
            if dispatch.inFlight {
                for target in batch { setUnconfirmed(target, MDMCommand.unconfirmedMessage(on: product)) }
            }
            throw CancellationError()
        } catch {
            if settlesUnconfirmed, let detail = dispatch.unconfirmedDetail(after: error) {
                for target in batch { setUnconfirmed(target, MDMCommand.unconfirmedMessage(on: product, detail: detail)) }
            }
            throw error
        }
    }

    mutating func set(_ target: MDMCommand.Target, _ outcome: MDMCommand.Outcome, detail: String? = nil) {
        // the first target still without an outcome, so a device listed twice
        // gets both
        if let index = targets.indices.first(where: { targets[$0] == target && outcomes[$0] == nil }) {
            outcomes[index] = outcome
            details[index] = detail
        }
    }

    /// The command may have been sent (2.3.0): not confirmed, never failed,
    /// with the product’s line that says to check the device first.
    mutating func setUnconfirmed(_ target: MDMCommand.Target, _ message: String) {
        set(target, .unconfirmed, detail: message)
    }

    /// Stopped: every device still without an outcome wasn’t sent to.
    mutating func stopRemaining() {
        for index in outcomes.indices where outcomes[index] == nil { outcomes[index] = .skipped(.stopped) }
    }

    /// Runs one device’s request; a failure becomes that device’s outcome.
    /// A cancellation goes up to the sender, which keeps what was sent
    /// (`stopRemaining`). Canceled while a write was on its way (2.0.0), the
    /// device "may have been sent" it (`MDMCommand.unconfirmedMessage(on:)`),
    /// never "not sent, stopped". The same after a 5xx, a timeout or a
    /// dropped connection once the write was started (2.1.0).
    mutating func each(_ target: MDMCommand.Target, _ body: () async throws -> MDMCommand.Outcome) async throws {
        let dispatch = RequestDispatch(matching: Self.isCommandWrite)
        do {
            let outcome = try await RequestDispatch.$current.withValue(dispatch) { try await body() }
            set(target, outcome)
        } catch is CancellationError {
            if dispatch.inFlight { setUnconfirmed(target, MDMCommand.unconfirmedMessage(on: product)) }
            throw CancellationError()
        } catch {
            // reached the server, then a 5xx, a timeout or a dropped connection (2.1.0):
            // not confirmed, never failed (2.3.0)
            if let detail = dispatch.unconfirmedDetail(after: error) {
                setUnconfirmed(target, MDMCommand.unconfirmedMessage(on: product, detail: detail))
            } else {
                set(target, .failed(error.localizedDescription))
            }
        }
    }

    var result: MDMCommand.Result {
        MDMCommand.Result(command: command,
                          outcomes: targets.indices.map {
                              MDMCommand.DeviceOutcome(target: targets[$0], outcome: outcomes[$0] ?? .failed("not sent."), detail: details[$0])
                          },
                          warning: warning)
    }
}
