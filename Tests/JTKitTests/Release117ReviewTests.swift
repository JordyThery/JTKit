import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// 1.17.0 review fixes: a command canceled once its request left is never
// "not sent", a failure before it left is never "may have been sent", one
// confirmation sends once, and only a demo session is exempt under tests.
// Made-up serials and hosts; no real network.

private let mac = MDMCommand.Target.appleBusiness(serial: "ZZTESTMAC001", kind: .computer)

private func isSend(_ request: RecordedRequest) -> Bool {
    request.method == "POST" && request.path == "/v1/mdmCommandExecutions"
}

private func created() -> MockResponse {
    .json(201, #"{"data":{"type":"mdmCommandExecutions","id":"EXEC1","attributes":{"devicesAccepted":1,"devicesRejected":0}}}"#)
}

private func acknowledged() -> MockResponse {
    .json(200, #"{"data":{"type":"mdmCommandExecutions","id":"EXEC1","attributes":{"statusSummary":{"total":1,"pending":0},"perDeviceStatus":[{"serialNumber":"ZZTESTMAC001","status":"Acknowledged"}]}}}"#)
}

@MainActor
private func confirmation(_ command: MDMCommand, on client: ABM.Client) -> MDMCommand.Confirmation {
    MDMCommand.Confirmation(command, plan: command.plan(for: [mac], on: .appleBusiness), on: .appleBusiness,
                            connectionName: "Lab Org", destination: client.commandDestination)
}

@MainActor
@Suite("1.17.0: review fixes")
struct Release117ReviewTests {
    @Test func canceledInFlightMayHaveBeenSent() async throws {
        let rig = AppleRig(MockServer { request in
            if request.path == Apple.tokenPath { return .json(200, tokenJSON(Apple.token, expiresIn: 3600)) }
            if isSend(request) { throw URLError(.cancelled) }
            return Apple.error(404)
        })
        let result = try await rig.client.send(.wipeComputer, to: [mac],
                                               approval: try confirmation(.wipeComputer, on: rig.client).approve())
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed])
        #expect(rig.api.filter(isSend).count == 1)
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed])
    func noConnectionMeansNotSent(code: URLError.Code) async throws {
        let rig = AppleRig(MockServer { request in
            if request.path == Apple.tokenPath { return .json(200, tokenJSON(Apple.token, expiresIn: 3600)) }
            if isSend(request) { throw URLError(code) }
            return Apple.error(404)
        })
        let result = try await rig.client.send(.wipeComputer, to: [mac],
                                               approval: try confirmation(.wipeComputer, on: rig.client).approve())
        guard case .failed(let message) = result.outcomes.first?.outcome else {
            Issue.record("expected failed, got \(result.outcomes)"); return
        }
        #expect(message.hasSuffix("Nothing was sent."))
    }

    @Test func aFailedSignInMeansNotSent() async throws {
        let rig = AppleRig(MockServer { request in
            if request.path == Apple.tokenPath { return .json(400, #"{"error":"invalid_client"}"#) }
            return created()
        })
        let result = try await rig.client.send(.wipeComputer, to: [mac],
                                               approval: try confirmation(.wipeComputer, on: rig.client).approve())
        guard case .failed(let message) = result.outcomes.first?.outcome else {
            Issue.record("expected failed, got \(result.outcomes)"); return
        }
        #expect(message.hasSuffix("Nothing was sent."))
        #expect(rig.api.filter(isSend).isEmpty)
    }

    @Test func oneConfirmationSendsOnce() async throws {
        let rig = AppleRig(Apple.server { request in
            if isSend(request) { return created() }
            if request.method == "GET", request.path.hasPrefix("/v1/mdmCommandExecutions/") { return acknowledged() }
            return nil
        })
        let asked = confirmation(.wipeComputer, on: rig.client)
        let first = try asked.approve()
        let second = try asked.approve()
        _ = try await rig.client.send(.wipeComputer, to: [mac], approval: first)
        do {
            _ = try await rig.client.send(.wipeComputer, to: [mac], approval: second)
            Issue.record("Expected a refusal")
        } catch let refusal as MDMCommand.Refusal {
            #expect(refusal.message.hasPrefix("This confirmation was already used."))
        }
        #expect(rig.api.filter(isSend).count == 1)
    }

    @Test func noRateLimitIsNoExemptionUnderTests() async throws {
        let server = Apple.server { isSend($0) ? created() : nil }
        let attempts = TestRun.AttemptLog(fileURL: FileManager.default.temporaryDirectory
            .appending(path: "jtkit-\(UUID().uuidString)/attempts.jsonl"))
        let recorder = ABM.recorder(.business, session: server.session, log: nil, connection: "Lab Org")
        let client = ABM.Client(service: .business, tokens: FixedToken("tok"), recorder: recorder, rateLimit: nil,
                                sleep: { _ in }, commandsUnderTests: .refused(log: attempts))
        #expect(!client.isDemoOrganization)
        let approval = try confirmation(.wipeComputer, on: client).approve()
        await #expect(throws: TestRun.Refusal.self) {
            _ = try await client.send(.wipeComputer, to: [mac], approval: approval)
        }
        #expect(server.requests.isEmpty)
        #expect(attempts.attempts().count == 1)
    }

    @Test func jamfProLostModeCanceledInFlightIsNotReportedAsNotSent() async throws {
        let target = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD001", id: "7", kind: .mobileDevice, managementID: "MGMT-7")
        let server = MockServer { _ in throw URLError(.cancelled) }
        let client = try JamfPlatform.Client(baseURL: URL(string: "https://lost.jamfcloud.example")!, scope: .organization,
                                             server: .jamfPro, signIn: .apiClient, tokens: FixedToken("tok"),
                                             recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf Pro"),
                                             sleep: { _ in }, random: { 0 })
        let approval = try MDMCommand.Confirmation(.playLostModeSound, plan: MDMCommand.playLostModeSound.plan(for: [target], on: .jamfPro),
                                                   on: .jamfPro, connectionName: "Lab Jamf",
                                                   destination: client.commandDestination).approve()
        let result = try await client.send(.playLostModeSound, to: [target], approval: approval)
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed])
        #expect(result.outcomes.map(\.detail) == [MDMCommand.jamfProUnconfirmedMessage])
    }
}
