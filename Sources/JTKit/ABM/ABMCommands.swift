import Foundation

// Device commands through Apple Business’s built-in device management
// (Apple Business API 2.9, 1.17.0): `POST v1/mdmCommandExecutions` sends one
// command to at most 100 serial numbers, `GET v1/mdmCommandExecutions/{id}`
// reads its status. Apple Business only: Apple School Manager has no such
// endpoint.
//
// - A send is one attempt: never repeated after a server error or a dropped
//   connection (Apple may have carried it out and has no idempotency key),
//   only after a 429 and once after a 401 with a new token (the client’s
//   rules for every Apple write). After a server error or no answer the
//   devices read “may have been sent” (`MDMCommand.Outcome.unconfirmed`).
// - After sending, the status is read for up to 30 seconds (first after 2 s,
//   then less often), and the watch stops once no device is pending. A
//   device that hasn’t answered by then is “waiting for the device”.
// - Stopped while waiting for Apple’s limit, a group isn’t sent; stopped
//   while the status is read, the command was sent and stays sent.
// - Lock’s and Lost Mode’s message, phone number and footnote are masked in
//   the activity log (`commandParam` is a personal block in `Redaction`).

extension ABM {
    /// At most this many serial numbers go into one command execution
    /// (Apple’s limit).
    public static let commandBatchSize = 100

    /// How long a command execution’s status is read after sending: from
    /// 2 s, growing ×1.5 to 10 s, 30 s in all (the first wait of 2 s
    /// included).
    public static let commandWatch = JamfPlatform.PollingPolicy(timeLimit: .seconds(28))

    /// The first wait before the status is read.
    static let firstStatusWait: Duration = .seconds(2)

    /// Apple’s command type for each command it carries; nil for the others.
    /// The three commands that set a secret (Recovery Lock, firmware
    /// password, FileVault key rotation) are deliberately absent.
    public static func commandType(_ command: MDMCommand) -> String? {
        switch command {
        case .lockComputer: "DEVICE_LOCK"
        case .wipeComputer, .wipeMobile: "ERASE_DEVICE"
        case .clearPasscode: "CLEAR_PASSCODE"
        case .enableLostMode: "ENABLE_LOST_MODE"
        case .disableLostMode: "DISABLE_LOST_MODE"
        case .playLostModeSound: "PLAY_LOST_MODE_SOUND"
        default: nil
        }
    }

    /// "Apple Business refused the command: the API account isn’t allowed …"
    public static let commandForbiddenMessage = "Apple Business refused the command: the API account isn’t allowed to send device commands. Add “View and manage devices using built-in device management” to its role in Apple Business."

    /// One command execution as Apple reports it. Every field is optional,
    /// and status words JTKit doesn’t know are kept as written.
    public struct CommandExecution: Sendable, Hashable {
        public var id: String
        public var commandType: String?
        public var channel: String?
        public var devicesAccepted: Int?
        public var devicesRejected: Int?
        /// Apple’s error for the whole execution, if any.
        public var error: String?
        public var createdDateTime: String?
        public var summary: StatusSummary?
        public var devices: [DeviceStatus]

        public init(id: String, commandType: String? = nil, channel: String? = nil, devicesAccepted: Int? = nil,
                    devicesRejected: Int? = nil, error: String? = nil, createdDateTime: String? = nil,
                    summary: StatusSummary? = nil, devices: [DeviceStatus] = []) {
            self.id = id
            self.commandType = commandType
            self.channel = channel
            self.devicesAccepted = devicesAccepted
            self.devicesRejected = devicesRejected
            self.error = error
            self.createdDateTime = createdDateTime
            self.summary = summary
            self.devices = devices
        }

        /// No device is pending any more: by the summary when Apple gives
        /// one, otherwise by every listed device’s status.
        public var isSettled: Bool {
            if let pending = summary?.pending { return pending == 0 }
            return !devices.isEmpty && devices.allSatisfy { $0.state != .pending }
        }

        public func device(serial: String) -> DeviceStatus? {
            devices.first { $0.serialNumber.caseInsensitiveCompare(serial) == .orderedSame }
        }
    }

    public struct StatusSummary: Sendable, Hashable {
        public var total: Int?
        public var pending: Int?
        public var acknowledged: Int?
        public var error: Int?

        public init(total: Int? = nil, pending: Int? = nil, acknowledged: Int? = nil, error: Int? = nil) {
            self.total = total
            self.pending = pending
            self.acknowledged = acknowledged
            self.error = error
        }
    }

    /// One device’s answer to a command execution.
    public struct DeviceStatus: Sendable, Hashable {
        public var serialNumber: String
        /// As Apple writes it, e.g. `Acknowledged`, `Error`.
        public var status: String?
        public var respondedAtDateTime: String?
        public var errorChain: [DeviceError]

        public init(serialNumber: String, status: String? = nil, respondedAtDateTime: String? = nil,
                    errorChain: [DeviceError] = []) {
            self.serialNumber = serialNumber
            self.status = status
            self.respondedAtDateTime = respondedAtDateTime
            self.errorChain = errorChain
        }

        public enum State: Sendable, Hashable {
            case acknowledged
            case error
            case pending
            /// A word JTKit doesn’t know, as written.
            case other(String)
        }

        public var state: State {
            let word = (status ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch word.lowercased().replacingOccurrences(of: "_", with: "") {
            case "acknowledged": return .acknowledged
            case "error": return .error
            case "", "pending": return .pending
            default: return .other(word)
            }
        }

        /// What became of the command on this device.
        public var outcome: MDMCommand.Outcome {
            switch state {
            case .acknowledged: return .acknowledged
            case .pending: return .waitingForDevice
            case .other(let word): return .reported(word)
            case .error:
                if errorChain.contains(where: { $0.errorCode == MDMCommand.lostModeErrorCode }) {
                    return .failed(MDMCommand.inLostModeMessage)
                }
                let lines = errorChain.map(\.line).filter { !$0.isEmpty }
                return .failed(lines.isEmpty ? "the device reported an error." : lines.joined(separator: "; "))
            }
        }
    }

    /// One item of a device’s error chain, as the device wrote it.
    public struct DeviceError: Sendable, Hashable {
        public var localizedDescription: String?
        public var errorCode: Int?
        public var errorDomain: String?

        public init(localizedDescription: String? = nil, errorCode: Int? = nil, errorDomain: String? = nil) {
            self.localizedDescription = localizedDescription
            self.errorCode = errorCode
            self.errorDomain = errorDomain
        }

        /// "The device is not supervised. (MCMDMErrorDomain 12064)"
        public var line: String {
            let code = [errorDomain, errorCode.map(String.init)].compactMap { $0 }.joined(separator: " ")
            let text = localizedDescription ?? ""
            switch (text.isEmpty, code.isEmpty) {
            case (false, false): return "\(text) (\(code))"
            case (false, true): return text
            case (true, false): return code
            case (true, true): return ""
            }
        }
    }

    /// Why Apple didn’t accept a command, when it says nothing: the whole
    /// line of `MDMCommand.Outcome.rejected(nil)` (1.17.2). Apple answers
    /// this way for a device that enrolled only minutes ago, and for a Mac
    /// that is already locked or has a lock waiting.
    public static let unexplainedRejection = "Apple Business didn’t accept it and gave no reason. This happens when a device has only just enrolled, or when a Mac is already locked or has a lock waiting."

    /// Apple’s counts from an answer that has no execution to follow (no ID)
    /// (1.17.1): Apple answers 201 with no ID, `devicesAccepted` 0 and
    /// `devicesRejected` the number of devices when it rejects them all.
    static func uncountedRejection(from data: Data) -> (rejected: Int?, error: String?) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let attributes = (root["data"] as? [String: Any])?["attributes"] as? [String: Any] else { return (nil, nil) }
        let rejected = (attributes["devicesRejected"] as? NSNumber)?.intValue
            ?? (attributes["devicesRejected"] as? String).flatMap(Int.init)
        let error = (attributes["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (rejected, error)
    }

    /// Reads a command execution’s answer tolerantly.
    static func commandExecution(from data: Data) -> CommandExecution? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let item = root["data"] as? [String: Any], let id = item["id"] as? String, !id.isEmpty else { return nil }
        let attributes = item["attributes"] as? [String: Any] ?? [:]
        func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue ?? (value as? String).flatMap(Int.init) }
        func text(_ value: Any?) -> String? { (value as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let summary = (attributes["statusSummary"] as? [String: Any]).map {
            StatusSummary(total: int($0["total"]), pending: int($0["pending"]), acknowledged: int($0["acknowledged"]),
                          error: int($0["error"]))
        }
        let devices = (attributes["perDeviceStatus"] as? [[String: Any]] ?? []).compactMap { device -> DeviceStatus? in
            guard let serial = text(device["serialNumber"]) else { return nil }
            let chain = (device["errorChain"] as? [[String: Any]] ?? []).map {
                DeviceError(localizedDescription: text($0["localizedDescription"]), errorCode: int($0["errorCode"]),
                            errorDomain: text($0["errorDomain"]))
            }
            return DeviceStatus(serialNumber: serial, status: text(device["status"]),
                                respondedAtDateTime: text(device["respondedAtDateTime"]), errorChain: chain)
        }
        return CommandExecution(id: id, commandType: text(attributes["commandType"]), channel: text(attributes["channel"]),
                                devicesAccepted: int(attributes["devicesAccepted"]),
                                devicesRejected: int(attributes["devicesRejected"]), error: text(attributes["error"]),
                                createdDateTime: text(attributes["createdDateTime"]), summary: summary, devices: devices)
    }

    /// Connection failures that mean the request never reached the server.
    static let notReachedCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
    ]

    /// What a refused or unanswered send means for its devices.
    ///
    /// - Parameter dispatched: the command’s request was handed to the
    ///   network. When it wasn’t (e.g. the sign-in failed), nothing was sent.
    static func commandOutcome(for error: any Error, dispatched: Bool = true) -> MDMCommand.Outcome {
        guard dispatched else { return .failed(notSentLine(error)) }
        guard let error = error as? ABM.APIError else { return .failed(error.localizedDescription) }
        switch error.kind {
        case .status(403, _, _, _):
            return .failed(commandForbiddenMessage)
        case let .status(status, _, _, _) where (500..<600).contains(status):
            return .unconfirmed
        case let .transport(_, _, code, _) where notReachedCodes.contains(code):
            return .failed(notSentLine(error))
        case .transport:
            return .unconfirmed
        case let .status(status, errors, _, _) where [400, 404, 409, 422].contains(status):
            let lines = errors.map(\.line).filter { !$0.isEmpty }
            return .failed("Apple Business refused the command (HTTP \(status))"
                           + (lines.isEmpty ? "." : ": " + lines.joined(separator: "; ")))
        default:
            return .failed(error.message())
        }
    }

    /// "… Nothing was sent." after the error’s own text.
    static func notSentLine(_ error: any Error) -> String {
        let text = (error as? ABM.APIError)?.message() ?? error.localizedDescription
        return text.hasSuffix("Nothing was sent.") ? text : "\(text) Nothing was sent."
    }

    /// Whether a request is a command execution being sent.
    static func isCommandSend(_ request: URLRequest) -> Bool {
        request.httpMethod == "POST" && (request.url?.path ?? "").hasSuffix("/v1/mdmCommandExecutions")
    }
}

extension ABM.Client {
    /// This organization, for a command’s confirmation
    /// (`MDMCommand.Confirmation(…, destination:)`): an approval given for
    /// another organization is refused.
    public var commandDestination: MDMCommand.Destination {
        MDMCommand.Destination("apple|\(organizationKey.lowercased())")
    }

    /// Sends a command through Apple Business’s built-in device management
    /// and reads its status for up to 30 seconds.
    ///
    /// - Parameters:
    ///   - targets: devices in Apple’s built-in device management
    ///     (`MDMCommand.Target.appleBusiness`). Never send a serial number on
    ///     the chance that Apple manages it: Apple doesn’t document the answer.
    ///   - approval: the answered confirmation, made with this client’s
    ///     `commandDestination`. Required for every command; refused when it
    ///     is for another command, organization or number of devices, or was
    ///     used before. It carries Lock’s and Lost Mode’s text.
    /// - Returns: per device: acknowledged, waiting for the device, failed
    ///   (the device’s own error), rejected by Apple, may have been sent
    ///   (`unconfirmed`), or skipped; the executions for `checkAgain`.
    /// - Throws: `MDMCommand.Refusal` when nothing is sent at all (Apple
    ///   School Manager, a command Apple doesn’t carry, no or a wrong
    ///   approval, no device to receive it); `TestRun.Refusal` under tests.
    public func send(_ command: MDMCommand, to targets: [MDMCommand.Target],
                     approval: MDMCommand.Confirmation.Approval?) async throws -> MDMCommand.Result {
        guard service == .business else {
            throw MDMCommand.Refusal("Apple School Manager has no device commands. Nothing was sent.")
        }
        guard let commandType = ABM.commandType(command) else {
            throw MDMCommand.Refusal("\(command.title) isn’t available through Apple Business. Nothing was sent.")
        }
        // a demo organization is answered inside the app
        if commandsUnderTests.refuses && !isDemoOrganization {
            commandsUnderTests.log?.record("Apple Business \(command.title): POST \(service.host)/v1/mdmCommandExecutions")
            throw TestRun.Refusal(TestRun.CommandPolicy.refusal)
        }
        let plan = command.plan(for: targets, on: .appleBusiness)
        try command.check(approval, on: .appleBusiness, receiving: plan.receiving.count, destination: commandDestination)
        guard !plan.receiving.isEmpty else {
            throw MDMCommand.Refusal("None of the selected devices can receive it. Nothing was sent.")
        }
        let parameters = approval?.parameters ?? MDMCommand.Parameters()

        var run = CommandRun(targets: targets, command: command.title(on: .appleBusiness), product: .appleBusiness)
        for skip in plan.skipped { run.set(skip.target, .skipped(skip.reason)) }

        // serial numbers checked before they go into a request; each sent once
        var serials = [String]()
        var targetsBySerial = [String: [MDMCommand.Target]]()
        for target in plan.receiving {
            guard let serial = try? ABM.checkedSerial(target.serial) else {
                run.set(target, .failed("“\(target.serial)” isn’t a serial number: it may hold only letters and digits. Nothing was sent."))
                continue
            }
            if targetsBySerial[serial] == nil { serials.append(serial) }
            targetsBySerial[serial, default: []].append(target)
        }
        func setAll(_ serial: String, _ outcome: MDMCommand.Outcome) {
            for target in targetsBySerial[serial] ?? [] { run.set(target, outcome) }
        }

        var executions = [MDMCommand.Execution]()
        var stoppedBeforeSending = false
        for start in stride(from: 0, to: serials.count, by: ABM.commandBatchSize) {
            let group = Array(serials[start..<min(start + ABM.commandBatchSize, serials.count)])
            if stoppedBeforeSending || Task.isCancelled {
                stoppedBeforeSending = true
                for serial in group { setAll(serial, .skipped(.stopped)) }
                continue
            }
            // whether the request left the Mac, when it ends without an answer
            let dispatch = RequestDispatch(matching: ABM.isCommandSend)
            do {
                let body = try Self.commandBody(type: commandType, serials: group, command: command, parameters: parameters)
                let response = try await RequestDispatch.$current.withValue(dispatch) {
                    try await send(HTTPRequest(method: "POST", path: "v1/mdmCommandExecutions", body: body,
                                               recordsBodies: true))
                }
                guard let execution = ABM.commandExecution(from: response.data) else {
                    // every device rejected, with nothing to follow (1.17.1)
                    let rejection = ABM.uncountedRejection(from: response.data)
                    if rejection.rejected == group.count {
                        for serial in group { setAll(serial, .rejected(rejection.error)) }
                        continue
                    }
                    // accepted, but no execution to follow
                    for serial in group { setAll(serial, .sent) }
                    run.warning = "Apple Business accepted \(command.title) but returned no command to follow; check the devices in Apple Business."
                    continue
                }
                executions.append(MDMCommand.Execution(id: execution.id, serials: group,
                                                       devicesAccepted: execution.devicesAccepted,
                                                       devicesRejected: execution.devicesRejected))
                for serial in group {
                    setAll(serial, execution.devicesRejected == group.count
                           ? .rejected(execution.error) : .sent)
                }
            } catch is CancellationError {
                stoppedBeforeSending = true
                // canceled once the request was on its way: Apple may have
                // carried it out. Otherwise (waiting for Apple’s limit) this
                // group isn’t sent.
                let outcome: MDMCommand.Outcome = dispatch.inFlight ? .unconfirmed : .skipped(.stopped)
                for serial in group { setAll(serial, outcome) }
            } catch {
                let outcome = ABM.commandOutcome(for: error, dispatched: dispatch.started)
                for serial in group { setAll(serial, outcome) }
            }
        }

        var result = run.result
        result.executions = executions
        let watched = executions.filter { ($0.devicesRejected ?? 0) < $0.serials.count }
        guard !watched.isEmpty else { return result }
        return await watch(result, executions: watched)
    }

    /// Reads the status of a command sent before once more (Check Again):
    /// one status read per execution, no watch.
    ///
    /// - Returns: `result` with the devices it reached updated; the others
    ///   keep their outcome.
    public func checkAgain(_ result: MDMCommand.Result) async throws -> MDMCommand.Result {
        var updated = result
        updated.warning = nil
        updated.watchWasStopped = false
        for execution in result.executions {
            let status = try await commandExecution(id: execution.id)
            updated = Self.applying(status, of: execution, to: updated)
        }
        return updated
    }

    /// One look at a command execution.
    public func commandExecution(id: String) async throws -> ABM.CommandExecution {
        let data = try await get("v1/mdmCommandExecutions/\(try RequestPathSegment.checked(id))", recordsBodies: true)
        guard let execution = ABM.commandExecution(from: data) else {
            throw ABM.APIError(.invalidResponse("The command’s status can’t be read."), service: service, appHints: hints)
        }
        return execution
    }

    // MARK: Private

    /// The status watch: Stop keeps every device sent; a read that fails
    /// leaves them sent with a warning.
    private func watch(_ result: MDMCommand.Result, executions: [MDMCommand.Execution]) async -> MDMCommand.Result {
        let latest = LatestExecutions()
        var updated = result
        do {
            try await sleep(ABM.firstStatusWait)
            _ = try await commandPoller.poll(check: { () async throws -> Bool in
                var settled = true
                for execution in executions {
                    let status = try await self.commandExecution(id: execution.id)
                    latest.set(status)
                    settled = settled && status.isSettled
                }
                return settled
            }, isDone: { $0 })
        } catch is CancellationError {
            updated.watchWasStopped = true
            updated.warning = "Stopped while reading the status: \(result.command) was sent. Use Check Again to read it."
        } catch {
            updated.warning = "The status couldn’t be read: \(error.localizedDescription) Use Check Again to read it."
        }
        for execution in executions {
            guard let status = latest.value(execution.id) else { continue }
            updated = Self.applying(status, of: execution, to: updated)
        }
        // still nothing from a device after the watch: waiting for it
        updated.outcomes = updated.outcomes.map { item in
            guard item.outcome == .sent, executions.contains(where: { execution in
                execution.serials.contains { $0.caseInsensitiveCompare(item.target.serial) == .orderedSame }
            }) else { return item }
            return MDMCommand.DeviceOutcome(target: item.target, outcome: .waitingForDevice)
        }
        return updated
    }

    /// The outcomes `status` gives the devices of `execution` that it
    /// reached. Apple may give only a count of rejected devices: then the
    /// devices it doesn’t list stay as they were, and a warning says how many
    /// weren’t accepted, without guessing which.
    static func applying(_ status: ABM.CommandExecution, of execution: MDMCommand.Execution,
                         to result: MDMCommand.Result) -> MDMCommand.Result {
        var updated = result
        var unlisted = [String]()
        updated.outcomes = result.outcomes.map { item in
            guard execution.serials.contains(where: { $0.caseInsensitiveCompare(item.target.serial) == .orderedSame }),
                  item.outcome.reachedDevice else { return item }
            if let device = status.device(serial: item.target.serial) {
                return MDMCommand.DeviceOutcome(target: item.target, outcome: device.outcome)
            }
            unlisted.append(item.target.serial)
            return item
        }
        let rejected = status.devicesRejected ?? execution.devicesRejected ?? 0
        if rejected > 0, !unlisted.isEmpty {
            let note = "Apple Business didn’t accept \(rejected) of the \(execution.serials.count) devices, without saying which. Not yet answered: \(unlisted.joined(separator: ", "))."
            updated.warning = [updated.warning, note].compactMap { $0 }.joined(separator: "\n")
        }
        return updated
    }

    /// The request body: channel `DEVICE`, the serial numbers, and Lock’s or
    /// Lost Mode’s text when given. Erase is sent plain (no option).
    static func commandBody(type: String, serials: [String], command: MDMCommand,
                            parameters: MDMCommand.Parameters) throws -> Data {
        var attributes: [String: Any] = [
            "commandType": type,
            "channel": "DEVICE",
            "targets": serials.map { ["serialNumber": $0] },
        ]
        var param = [String: String]()
        if command.takesMessage(on: .appleBusiness) {
            if !parameters.message.isEmpty { param["message"] = parameters.message }
            if !parameters.phoneNumber.isEmpty { param["phoneNumber"] = parameters.phoneNumber }
            if command.takesFootnote, !parameters.footnote.isEmpty { param["footnote"] = parameters.footnote }
        }
        if command == .enableLostMode, param["message"] == nil, param["phoneNumber"] == nil {
            throw MDMCommand.Refusal("Enter a message, a phone number or both.")
        }
        if !param.isEmpty { attributes["commandParam"] = param }
        return try JSONSerialization.data(withJSONObject: ["data": ["type": "mdmCommandExecutions", "attributes": attributes]],
                                          options: [.sortedKeys])
    }
}

/// The last status read of each execution during a watch.
private nonisolated final class LatestExecutions: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: ABM.CommandExecution] = [:]

    func set(_ execution: ABM.CommandExecution) { lock.withLock { values[execution.id] = execution } }
    func value(_ id: String) -> ABM.CommandExecution? { lock.withLock { values[id] } }
}
