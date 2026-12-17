import Foundation
@testable import JTKit
import JTKitTestSupport

/// A value shared between a test and the fake server’s handler.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    @discardableResult
    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&stored) }
    }
}

/// Counts calls: `next()` returns 1, 2, 3…
final class Counter: @unchecked Sendable {
    private let count = Locked(0)
    var value: Int { count.value }

    func next() -> Int {
        count.withLock { $0 += 1; return $0 }
    }
}

/// Records waits instead of waiting.
final class SleepLog: @unchecked Sendable {
    private let waits = Locked<[Duration]>([])
    var recorded: [Duration] { waits.value }

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        waits.withLock { $0.append(duration) }
    }
}

/// A clock tests move by hand.
final class TestClock: @unchecked Sendable {
    private let current = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { current.value }

    func advance(by seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

/// The bearer token a client sends, without a sign-in.
struct FixedToken: BearerTokenSource {
    let tokens: Locked<[String]>
    let forgotten = Counter()

    init(_ values: String...) {
        tokens = Locked(values)
    }

    func token() async throws -> String {
        tokens.value.first ?? "token"
    }

    func forgetToken() async {
        _ = forgotten.next()
        tokens.withLock { if $0.count > 1 { $0.removeFirst() } }
    }
}

func tokenJSON(_ token: String, expiresIn: Int = 900) -> String {
    #"{"access_token":"\#(token)","expires_in":\#(expiresIn),"token_type":"Bearer"}"#
}

extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

// MARK: - Confirmed commands

extension MDMCommand {
    /// The answer a person gives to the command’s confirmation (the typed
    /// count, the PIN twice), or nil for a command that needs none: what an
    /// app passes as `approval`.
    func answered(for targets: [Target], on product: Product, overPlatformAPI: Bool = false,
                  pin: String = "", destination: Destination? = nil) throws -> Confirmation.Approval? {
        guard needsApproval(on: product) else { return nil }
        let confirmation = Confirmation(self, plan: plan(for: targets, on: product, overPlatformAPI: overPlatformAPI),
                                        on: product, connectionName: "Lab", destination: destination)
        return try confirmation.approve(typedCount: confirmation.typedCount.map(String.init) ?? "", pin: pin, pinAgain: pin)
    }
}

extension JamfPlatform.Client {
    /// Sends a command after answering its confirmation, as an app does.
    func sendConfirmed(_ command: MDMCommand, to targets: [MDMCommand.Target], pin: String = "") async throws -> MDMCommand.Result {
        let approval = try command.answered(for: targets, on: .jamfPro, overPlatformAPI: server == .platformAPI, pin: pin,
                                            destination: commandDestination)
        return try await send(command, to: targets, approval: approval)
    }

    /// Deletes a record after answering its confirmation, as an app does;
    /// `.allowed` under tests (a mock server or a demo network).
    func deleteComputerConfirmed(id: String) async throws {
        try await deleteComputer(id: id, approval: try MDMCommand.ConfirmedAction.deleteJamfProRecords.answered(destination: commandDestination),
                                 underTests: .allowed)
    }

    func deleteMobileDeviceConfirmed(id: String) async throws {
        try await deleteMobileDevice(id: id, approval: try MDMCommand.ConfirmedAction.deleteJamfProRecords.answered(destination: commandDestination),
                                     underTests: .allowed)
    }
}

extension MDMCommand.ConfirmedAction {
    /// The answered confirmation of this action for `count` items, as an app makes it.
    func answered(count: Int = 1, destination: MDMCommand.Destination?) throws -> MDMCommand.Confirmation.Approval {
        try MDMCommand.Confirmation(action: title, subject: nil, count: count, message: "", irreversible: false,
                                    connectionName: "Lab", isDestructive: true)
            .confirming(self, destination: destination).approve()
    }
}

extension ABM.Client {
    /// Sends a write after answering its confirmation, as an app does.
    func submitConfirmed(_ activity: ABM.Activity) async throws -> String? {
        try await submit(activity, approval: try MDMCommand.ConfirmedAction.apple(activity.type)
            .answered(count: activity.serials.count, destination: commandDestination))
    }

    func performConfirmed(_ activity: ABM.Activity) async throws -> ABM.ActivityOutcome {
        try await perform(activity, approval: try MDMCommand.ConfirmedAction.apple(activity.type)
            .answered(count: activity.serials.count, destination: commandDestination))
    }
}

extension JamfSchool.Client {
    /// Sends a command after answering its confirmation, as an app does.
    func sendConfirmed(_ command: MDMCommand, to targets: [MDMCommand.Target]) async throws -> MDMCommand.Result {
        try await send(command, to: targets, approval: try command.answered(for: targets, on: .jamfSchool,
                                                                             destination: commandDestination))
    }

    /// Moves a record to the trash after answering its confirmation.
    func trashConfirmed(udid: String) async throws {
        try await trash(udid: udid, approval: try MDMCommand.ConfirmedAction.moveToTrash.answered(destination: commandDestination),
                        underTests: .allowed)
    }
}

extension Graph.Client {
    /// Sends a command after answering its confirmation, as an app does.
    func sendConfirmed(_ command: MDMCommand, to targets: [MDMCommand.Target]) async throws -> MDMCommand.Result {
        try await send(command, to: targets, approval: try command.answered(for: targets, on: .intune,
                                                                             destination: commandDestination))
    }

    /// Sends a command to one device after answering its confirmation.
    func performConfirmed(_ command: MDMCommand, intuneDeviceID id: String) async throws {
        let device = [MDMCommand.Target(serial: "S1", recordID: id, kind: .computer),
                      MDMCommand.Target(serial: "S2", recordID: id, kind: .mobileDevice)]
        let approval = command.intuneRequest(deviceID: "") == nil ? nil
            : try command.answered(for: Array(device.filter { command.applies(to: $0.kind, on: .intune) }.prefix(1)), on: .intune,
                                   destination: commandDestination)
        try await perform(command, intuneDeviceID: id, approval: approval)
    }
}
