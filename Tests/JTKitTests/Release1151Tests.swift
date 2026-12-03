import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// 1.15.1: Redeploy Jamf Framework and the LAPS settings read name both of
// the privileges Jamf Pro needs for them, not only the first.

private func direct(_ server: MockServer) throws -> JamfPlatform.Client {
    try JamfPlatform.Client(baseURL: URL(string: "https://jamf.example.com")!, scope: .organization, server: .jamfPro,
                            tokens: FixedToken("tok"),
                            recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf Pro"),
                            sleep: { _ in }, random: { 0 })
}

private let mac = MDMCommand.Target(serial: "ZZTESTMAC001", recordID: "7", kind: .computer,
                                    udid: "5D3B6C1A-0000-1111-2222-333344445555", managementID: "M-7")

@Suite("Two-privilege calls name both privileges")
struct TwoPrivilegeCallTests {

    /// The privileges JTKit names for each request a call sends.
    private func named(_ server: MockServer, _ call: (JamfPlatform.Client) async -> Void)
        async throws -> [(path: String, privileges: [String])] {
        let seen = Locked<[(path: String, privileges: [String])]>([])
        var client = try direct(server)
        client.observePrivileges = { path, _, privileges in
            seen.withLock { $0.append((path, privileges.map(\.rawValue))) }
        }
        await call(client)
        return seen.value
    }

    @Test("Redeploy Jamf Framework: Install Package and Read Computer Check-In, as Jamf Pro’s API description lists")
    func redeploy() async throws {
        let seen = try await named(MockServer { _ in .json(200, "{}") }) { client in
            _ = try? await client.sendConfirmed(.redeployFramework, to: [mac])
        }
        let request = try #require(seen.only)
        #expect(request.path == "pro/v1/jamf-management-framework/redeploy/7")
        #expect(request.privileges == ["Send Computer Remote Command to Install Package", "Read Computer Check-In"])
        #expect(Set(request.privileges) == Set(try #require(PrivilegeTableTests.listed(path: request.path, method: "POST"))))
    }

    @Test("A refused Redeploy Jamf Framework names both privileges")
    func refusedRedeploy() async throws {
        let server = MockServer { _ in .json(403, "{}") }
        let result = try await direct(server).sendConfirmed(.redeployFramework, to: [mac])
        #expect(result.sent.isEmpty)
        #expect(result.problems?.contains("The API role is missing one of these privileges: “Send Computer Remote Command to Install Package”, “Read Computer Check-In”.") == true)
    }

    @Test("The LAPS settings read: Read User-Initiated Enrollment and Update Local Admin Password Settings")
    func lapsSettings() async throws {
        let seen = try await named(MockServer { _ in .json(200, #"{"passwordRotationTime":3600}"#) }) { client in
            #expect(await client.localAdminRotationTime() == 3600)
        }
        let request = try #require(seen.only)
        #expect(request.path == "pro/v2/local-admin-password/settings")
        #expect(request.privileges == ["Read User-Initiated Enrollment", "Update Local Admin Password Settings"])
        #expect(Set(request.privileges) == Set(try #require(PrivilegeTableTests.listed(path: request.path, method: "GET"))))
    }

    @Test("A refused LAPS settings read still answers nil")
    func refusedLAPSSettings() async throws {
        #expect(await (try direct(MockServer { _ in .json(403, "{}") })).localAdminRotationTime() == nil)
    }

    @Test("Each command’s own privilege is unchanged")
    func singlePrivilege() {
        #expect(MDMCommand.redeployFramework.privilege(for: .computer) == .sendComputerInstallPackageCommand)
    }
}
