import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// Follow-up of the 23 December 2026 review (after 2.1.0). Made-up serials and hosts; no real network.

private let followupPad = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD011", id: "7", kind: .mobileDevice, managementID: "MGMT-7")

private func followupMessage(_ outcome: MDMCommand.Outcome) -> String {
    if case let .failed(text) = outcome { return text }
    return "\(outcome)"
}

@Suite("After 2.1.0: “may have been sent” only when the command could have reached the server")
struct UnconfirmedWriteFollowupTests {
    /// The first token works for reads; after the command’s 401, signing in
    /// again finds no network: the command itself was never carried out.
    final class SignInTimesOut: BearerTokenSource, @unchecked Sendable {
        let calls = Locked(0)
        func token() async throws -> String {
            if calls.withLock({ $0 += 1; return $0 }) == 1 { return "tok-1" }
            throw HTTPError.transport(method: "POST", path: "/api/oauth/token", code: .timedOut, message: "The request timed out.")
        }
        func forgetToken() async {}
    }

    @Test func aSignInThatTimesOutAfterA401IsNotUnconfirmed() async throws {
        let server = MockServer { _ in .json(401, "{}") }
        let client = try JamfPlatform.Client(baseURL: URL(string: "https://lab.jamf.example")!, scope: .organization, server: .jamfPro,
                                             signIn: .apiClient, tokens: SignInTimesOut(),
                                             recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf Pro"),
                                             sleep: { _ in }, random: { 0 })
        let result = try await client.send(.restartMobile, to: [followupPad], approval: nil)
        #expect(!followupMessage(result.outcomes[0].outcome).contains("may have been sent"))
    }

    @Test(arguments: [URLError.Code.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                      .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired,
                      .secureConnectionFailed, .appTransportSecurityRequiresSecureConnection])
    func aConnectionThatNeverGotThroughTLSIsNotUnconfirmed(_ code: URLError.Code) async throws {
        let server = MockServer { request in
            if request.method == "POST" { throw URLError(code) }
            return .json(404, "{}")
        }
        let client = try JamfPlatform.Client(baseURL: URL(string: "https://lab.jamf.example")!, scope: .organization, server: .jamfPro,
                                             signIn: .apiClient, tokens: FixedToken("tok"),
                                             recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf Pro"),
                                             sleep: { _ in }, random: { 0 })
        let result = try await client.send(.restartMobile, to: [followupPad], approval: nil)
        #expect(!followupMessage(result.outcomes[0].outcome).contains("may have been sent"))
        #expect(RequestDispatch.unconfirmedDetail(of: URLError(code)) == nil)
    }
}
