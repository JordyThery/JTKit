import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// Review of 27 December 2026 (2.3.0): a command that reached the server and got no clear
// answer is not confirmed, on every product. Made-up serials and hosts; no real network.

private func jamfPro(_ server: MockServer) throws -> JamfPlatform.Client {
    try JamfPlatform.Client(baseURL: URL(string: "https://lab.jamf.example")!, scope: .organization, server: .jamfPro,
                            signIn: .apiClient, tokens: FixedToken("tok"),
                            recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf Pro"),
                            sleep: { _ in }, random: { 0 })
}

private func school(_ server: MockServer) throws -> JamfSchool.Client {
    try JamfSchool.Client(address: "school.jamf.example", networkID: "999001", apiKey: "KEY",
                          recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf School"),
                          sleep: { _ in }, random: { 0 })
}

private func intune(_ server: MockServer) -> Graph.Client {
    Graph.Client(tokens: FixedToken("tok"), access: .application,
                 recorder: Graph.recorder(session: server.session, log: nil, connection: "Contoso"),
                 tenantID: "contoso.example", sleep: { _ in }, random: { 0 })
}

private func approve(_ command: MDMCommand, _ targets: [MDMCommand.Target], on product: MDMCommand.Product,
                     destination: MDMCommand.Destination?) throws -> MDMCommand.Confirmation.Approval {
    let confirmation = MDMCommand.Confirmation(command, plan: command.plan(for: targets, on: product), on: product,
                                               connectionName: "Lab", destination: destination)
    return try confirmation.approve(typedCount: confirmation.typedCount.map(String.init) ?? "")
}

private let iPad = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD001", id: "7", kind: .mobileDevice, managementID: "MGMT-7")
private let schoolPad = MDMCommand.Target.jamfSchool(serial: "ZZTESTIPD002", udid: "00008103-001A2C3E0C38001E", kind: .mobileDevice)
private let intunePad = MDMCommand.Target.intune(serial: "ZZTESTPAD003", managedDeviceID: "i-1", kind: .mobileDevice)

/// What the server does with the command’s write.
enum NoClearAnswer: String, CaseIterable, Sendable {
    case serverError, timeout, lostConnection

    var server: MockServer {
        switch self {
        case .serverError: MockServer { _ in .json(503, "{}") }
        case .timeout: MockServer { _ in throw URLError(.timedOut) }
        case .lostConnection: MockServer { _ in throw URLError(.networkConnectionLost) }
        }
    }
}

@MainActor
@Suite("2.3.0: a command that got a server error, a timeout or a lost connection is not confirmed, never failed")
struct UnconfirmedOutcomeTests {
    /// Not confirmed, with the product’s own line that keeps the advice.
    private func expectUnconfirmed(_ result: MDMCommand.Result, product: String, _ answer: NoClearAnswer) {
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed], "\(answer)")
        let line = result.outcomes[0].line ?? ""
        #expect(line.hasPrefix("\(product) didn’t confirm the command ("), "\(answer)")
        #expect(line.hasSuffix("It may have been sent: check the device in \(product) before sending it again."), "\(answer)")
        #expect(!line.contains("Apple Business"))
        // never counted as sent or failed
        #expect(result.sent.isEmpty)
        #expect(result.statusSummary == "1 not confirmed.")
        #expect(result.problems == "\(result.outcomes[0].target.serial): \(line)")
    }

    @Test(arguments: NoClearAnswer.allCases)
    func jamfPro(answer: NoClearAnswer) async throws {
        let client = try JTKitTests.jamfPro(answer.server)
        let result = try await client.send(.wipeMobile, to: [iPad],
                                           approval: try approve(.wipeMobile, [iPad], on: .jamfPro, destination: client.commandDestination))
        expectUnconfirmed(result, product: "Jamf Pro", answer)
    }

    @Test(arguments: NoClearAnswer.allCases)
    func jamfSchool(answer: NoClearAnswer) async throws {
        let client = try school(answer.server)
        let result = try await client.send(.wipeMobile, to: [schoolPad],
                                           approval: try approve(.wipeMobile, [schoolPad], on: .jamfSchool,
                                                                 destination: client.commandDestination))
        expectUnconfirmed(result, product: "Jamf School", answer)
    }

    @Test(arguments: NoClearAnswer.allCases)
    func intune(answer: NoClearAnswer) async throws {
        let client = JTKitTests.intune(answer.server)
        let result = try await client.send(.wipeMobile, to: [intunePad],
                                           approval: try approve(.wipeMobile, [intunePad], on: .intune,
                                                                 destination: client.commandDestination))
        expectUnconfirmed(result, product: "Intune", answer)
    }

    @Test("A refusal, or a server that couldn’t be reached, stays failed")
    func refusedStaysFailed() async throws {
        for server in [MockServer { _ in .json(400, #"{"httpStatus":400,"errors":[]}"#) },
                       MockServer { _ in throw URLError(.cannotConnectToHost) }] {
            let result = try await JTKitTests.jamfPro(server).send(.restartMobile, to: [iPad], approval: nil)
            guard case .failed = result.outcomes[0].outcome else {
                Issue.record("expected a failure, got \(result.outcomes[0].outcome)")
                continue
            }
            #expect(result.outcomes[0].detail == nil)
        }
    }

    @Test("The activity log says “not confirmed” as a warning, and keeps the advice to check the device first")
    func activityLog() async throws {
        let client = try JTKitTests.jamfPro(NoClearAnswer.serverError.server)
        let result = try await client.send(.restartMobile, to: [iPad], approval: nil)
        let log = ActivityLog()
        log.recordCommand(result.command, outcomes: result.outcomes, warning: result.warning, service: "Jamf Pro", connection: "Lab")
        let entry = try #require(log.entries.first)
        #expect(entry.detail == "\(result.command) not confirmed for 1 device")
        #expect(entry.isWarning && !entry.isFailure)
        #expect(entry.note == "ZZTESTPAD001: Jamf Pro didn’t confirm the command (HTTP 503). It may have been sent: "
                + "check the device in Jamf Pro before sending it again.")
    }

    @Test("Sent to one, not confirmed for another: a warning that names the one to check")
    func mixed() {
        let other = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD002", id: "8", kind: .mobileDevice, managementID: "MGMT-8")
        let log = ActivityLog()
        log.recordCommand("Restart", outcomes: [
            .init(target: iPad, outcome: .sent),
            .init(target: other, outcome: .unconfirmed, detail: MDMCommand.unconfirmedMessage(on: .intune, detail: "HTTP 502")),
        ], service: "Intune", connection: nil)
        let entry = log.entries[0]
        #expect(entry.detail == "Sent Restart to 1 of 2 devices")
        #expect(entry.isWarning && !entry.isFailure)
        #expect(entry.note == "ZZTESTPAD002: Intune didn’t confirm the command (HTTP 502). It may have been sent: "
                + "check the device in Intune before sending it again.")
    }

    @Test("Apple Business keeps its own line; a detail is only for the other products")
    func appleBusinessLine() {
        let item = MDMCommand.DeviceOutcome(target: .appleBusiness(serial: "ZZTESTPAD009", kind: .mobileDevice), outcome: .unconfirmed)
        #expect(item.detail == nil && item.line == MDMCommand.unconfirmedMessage)
    }
}
