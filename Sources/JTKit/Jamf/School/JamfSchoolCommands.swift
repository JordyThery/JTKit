import Foundation

// Jamf School’s commands, Move to Trash and moving location. One device resource serves Macs and mobile devices alike.
// A command is never repeated after a server error, only after a 429; a
// failure can come under HTTP 200 (`JamfSchool.APIError.check`).

extension JamfSchool {
    /// What became of each device in a location move. The move reports per
    /// device inside a success, so these are read rather than the status.
    public struct MoveOutcome: Sendable, Hashable {
        public var moved: [String] = []
        public var notFound: [String] = []
        /// Already in that location; not a failure.
        public var alreadyThere: [String] = []
        public var failed: [String] = []

        public init() {}

        /// UDIDs that didn’t end up where they were asked to go.
        public var unmoved: [String] { notFound + failed }
    }

    /// Jamf School takes at most twenty devices per move; `move(udids:toLocation:)`
    /// sends them in batches of this size. Public for an app that sends its
    /// own batches, to say per batch what moved (Checkpoint).
    public static let moveBatchSize = 20
}

extension JamfSchool.Client {
    /// Sends a command to the devices it applies to, one request per device
    /// (`devices/{udid}/refresh`, `restart`, `wipe`, `unenroll`). The fields
    /// the endpoints require are sent and always false: restarting never
    /// clears the passcode, wiping never clears Activation Lock.
    ///
    /// - Parameter approval: the answered confirmation, from
    ///   `MDMCommand.Confirmation.approve(...)`. Required for Wipe and Remove
    ///   MDM Profile (`needsApproval(on:)`), and then for exactly this
    ///   command on Jamf School and the devices that receive it.
    /// - Throws: `MDMCommand.Refusal` for a command Jamf School doesn’t have,
    ///   and for no or another approval. Stopped during a wait, it returns
    ///   what was sent, the rest `.skipped(.stopped)` (1.3.2).
    public func send(_ command: MDMCommand, to targets: [MDMCommand.Target],
                     approval: MDMCommand.Confirmation.Approval?) async throws -> MDMCommand.Result {
        try command.check(approval, on: .jamfSchool, receiving: command.plan(for: targets, on: .jamfSchool).receiving.count,
                          destination: commandDestination)
        return try await sendCommand(command, to: targets)
    }

    /// This instance, for a confirmation (2.0.0): an approval given for
    /// another Jamf School connection is refused.
    public var commandDestination: MDMCommand.Destination {
        MDMCommand.Destination("jamfschool|\(baseURL.absoluteString.lowercased())")
    }

    private func sendCommand(_ command: MDMCommand, to targets: [MDMCommand.Target]) async throws -> MDMCommand.Result {
        let action: String
        let form: String?
        switch command {
        case .updateInventory: (action, form) = ("refresh", nil)
        case .restartMobile: (action, form) = ("restart", "clearPasscode=false")
        case .wipeComputer, .wipeMobile: (action, form) = ("wipe", "clearActivationLock=false")
        case .unmanage: (action, form) = ("unenroll", nil)
        default: throw MDMCommand.Refusal("\(command.title) isn’t available in Jamf School.")
        }
        let plan = command.plan(for: targets, on: .jamfSchool)
        var run = CommandRun(targets: targets, command: command.title, product: .jamfSchool)
        for skip in plan.skipped { run.set(skip.target, .skipped(skip.reason)) }
        do {
            for target in plan.receiving {
                try await run.each(target) {
                    let udid = try Self.validatedUDID(target.recordID)
                    _ = try await send(HTTPRequest(method: "POST", path: "api/devices/\(udid)/\(action)",
                                                   body: form.map { Data($0.utf8) },
                                                   contentType: form == nil ? nil : "application/x-www-form-urlencoded; charset=utf-8"))
                    return .sent
                }
            }
        } catch is CancellationError {
            // stopped during a wait: what was sent stays sent
            run.stopRemaining()
        }
        return run.result
    }

    /// Moves a device’s record to the trash (`DELETE devices/{udid}/`, with
    /// the trailing slash the API documents). Unlike Jamf Pro’s delete it can
    /// be restored in Jamf School; the device stops being managed.
    ///
    /// - Parameters:
    ///   - approval: the answered confirmation (2.0.0), made with
    ///     `confirming(.moveToTrash, destination: commandDestination)`; it
    ///     covers `deviceCount` devices, each once.
    ///   - underTests: refused under tests (2.0.0), except on a demo session;
    ///     `.allowed` for a mock server.
    public func trash(udid: String, approval: MDMCommand.Confirmation.Approval?,
                      underTests: TestRun.CommandPolicy = .refusedUnderTests()) async throws {
        let safe = try Self.validatedUDID(udid)
        if underTests.refuses && !DemoBoundary.isDemoSession(recorder.session) {
            underTests.log?.record("Jamf School Move to Trash: DELETE \(baseURL.host() ?? "")")
            throw TestRun.Refusal(TestRun.CommandPolicy.recordRefusal)
        }
        try MDMCommand.ConfirmedAction.moveToTrash.check(approval, destination: commandDestination, item: safe.lowercased())
        _ = try await send(HTTPRequest(method: "DELETE", path: "api/devices/\(safe)/"))
    }

    /// Moves devices to another location (`PUT devices/migrate`, JSON), in
    /// batches of twenty. Always the bulk endpoint, also for one device: the
    /// single-device one takes an identifier documented nowhere.
    ///
    /// A device with an assigned owner can only move when the owner is in the
    /// district or Cross Location Enrollment is on; Jamf School then reports
    /// it under `failed`, inside a success.
    @discardableResult
    public func move(udids: [String], toLocation locationID: String) async throws -> JamfSchool.MoveOutcome {
        struct Answer: Decodable {
            let devicesMoved: [String]?
            let devicesNotFound: [String]?
            let devicesLocationSame: [String]?
            let devicesMoveFailed: [String]?
        }
        let safe = try udids.map(Self.validatedUDID)
        var outcome = JamfSchool.MoveOutcome()
        for start in stride(from: 0, to: safe.count, by: JamfSchool.moveBatchSize) {
            let batch = Array(safe[start..<min(start + JamfSchool.moveBatchSize, safe.count)])
            // JSON, not a form: a form-encoded PUT arrives empty (UDIDArrayEmpty)
            let body = try JSONSerialization.data(withJSONObject: ["udids": batch, "locationId": locationID] as [String: Any])
            let data = try await send(HTTPRequest(method: "PUT", path: "api/devices/migrate", body: body,
                                                  contentType: "application/json"))
            let answer = try? JSONDecoder().decode(Answer.self, from: data)
            outcome.moved += answer?.devicesMoved ?? []
            outcome.notFound += answer?.devicesNotFound ?? []
            outcome.alreadyThere += answer?.devicesLocationSame ?? []
            outcome.failed += answer?.devicesMoveFailed ?? []
        }
        return outcome
    }

    static func validatedUDID(_ value: String) throws -> String {
        do {
            return try JamfPro.validatedIdentifier(value)
        } catch {
            throw JamfSchool.APIError(.invalidIdentifier(String(value.prefix(64))))
        }
    }
}
