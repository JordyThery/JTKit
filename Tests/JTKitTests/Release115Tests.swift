import CryptoKit
import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// 1.15.0: Restart and Shut Down for Macs on Jamf Pro, and the User-Agent in
// the form Jamf’s application header guidelines ask for, on every request.

private let environmentID = "00000000-0000-4000-8000-0000000000e7"

private let mac = MDMCommand.Target(serial: "ZZTESTMAC001", recordID: "7", kind: .computer,
                                    udid: "5D3B6C1A-0000-1111-2222-333344445555", managementID: "M-7")
private let macWithoutID = MDMCommand.Target(serial: "ZZTESTMAC002", recordID: "8", kind: .computer)
private let iPad = MDMCommand.Target(serial: "ZZTESTIPD002", recordID: "12", kind: .mobileDevice,
                                     udid: "00008103-001A2C3E0C38001E", managementID: "M-12")

private func direct(_ server: MockServer, log: ActivityLog? = nil) throws -> JamfPlatform.Client {
    try JamfPlatform.Client(baseURL: URL(string: "https://jamf.example.com")!, scope: .organization, server: .jamfPro,
                            tokens: FixedToken("tok"),
                            recorder: RequestRecorder(session: server.session, log: log, service: "Jamf Pro"),
                            sleep: { _ in }, random: { 0 })
}

private func gateway(_ server: MockServer) throws -> JamfPlatform.Client {
    try JamfPlatform.Client(baseURL: URL(string: "https://eu.api.jamfcloud.com")!, scope: .environment(environmentID),
                            tokens: FixedToken("tok"),
                            recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf Pro"),
                            sleep: { _ in }, random: { 0 })
}

private func commandData(_ request: RecordedRequest) -> NSDictionary? {
    let object = (try? JSONSerialization.jsonObject(with: request.body)) as? NSDictionary
    return object?["commandData"] as? NSDictionary
}

private func managementIDs(_ request: RecordedRequest) -> [String] {
    let object = (try? JSONSerialization.jsonObject(with: request.body)) as? NSDictionary
    return (object?["clientData"] as? [NSDictionary] ?? []).compactMap { $0["managementId"] as? String }
}

// MARK: - Restart and Shut Down Computer

@Suite("Restart and Shut Down Computer")
struct ComputerPowerCommandTests {

    @Test("Macs on Jamf Pro only; Jamf School and Intune keep Restart Device")
    func applies() {
        for command in [MDMCommand.restartComputer, .shutDownComputer] {
            #expect(command.applies(to: .computer, on: .jamfPro))
            #expect(!command.applies(to: .mobileDevice, on: .jamfPro))
            for product in [MDMCommand.Product.jamfSchool, .intune] {
                #expect(!command.applies(to: .computer, on: product))
                #expect(!command.applies(to: .mobileDevice, on: product))
            }
            #expect(command.intuneRequest(deviceID: "i-1") == nil)
        }
    }

    @Test("Titles, privileges from Jamf Pro’s list, and the rules of the mobile Restart and Shut Down")
    func rules() {
        #expect(MDMCommand.restartComputer.title == "Restart Computer")
        #expect(MDMCommand.shutDownComputer.title == "Shut Down Computer")
        #expect(MDMCommand.restartComputer.privilege(for: .computer).rawValue == "Send Computer Restart Command")
        #expect(MDMCommand.shutDownComputer.privilege(for: .computer).rawValue == "Send Computer Shut Down Command")
        for command in [MDMCommand.restartComputer, .shutDownComputer] {
            #expect(command.isDestructive == MDMCommand.restartMobile.isDestructive)
            #expect(command.canBeUndone)
            #expect(!command.needsPIN(on: .jamfPro))
            #expect(!command.needsApproval(on: .jamfPro))
            #expect(command.worksOverPlatformAPI)
        }
        #expect(MDMCommand.allCases.filter(\.canNotifyUser) == [.restartComputer])
    }

    @Test("The consequence says whether the user is asked")
    func consequences() {
        #expect(MDMCommand.restartComputer.consequence(on: .jamfPro)
                == "The Mac will restart immediately. Unsaved work in open apps may be lost.")
        let asking = MDMCommand.restartComputer.consequence(on: .jamfPro, notifyingUser: true)
        #expect(asking.contains("asked to restart"))
        #expect(asking.contains("macOS 11.4 or later"))
        #expect(MDMCommand.shutDownComputer.consequence(on: .jamfPro, notifyingUser: true)
                == MDMCommand.shutDownComputer.consequence(on: .jamfPro))
    }

    @Test("Like the mobile ones: a plain dialog, no number to type, also for many Macs")
    func confirmation() throws {
        let macs = (1...3).map { MDMCommand.Target(serial: "ZZTESTMAC00\($0)", recordID: "\($0)", kind: .computer,
                                                   managementID: "M-\($0)") }
        for command in [MDMCommand.restartComputer, .shutDownComputer] {
            let confirmation = MDMCommand.Confirmation(command, plan: command.plan(for: macs, on: .jamfPro),
                                                       on: .jamfPro, connectionName: "Lab")
            let mobile = MDMCommand.Confirmation(.restartMobile, plan: MDMCommand.restartMobile.plan(for: [iPad], on: .jamfPro),
                                                 on: .jamfPro, connectionName: "Lab")
            #expect(confirmation.typedCount == nil)
            #expect(!confirmation.needsTyping)
            #expect(confirmation.connectionLine == mobile.connectionLine)
            #expect(confirmation.isDestructive == mobile.isDestructive)
            #expect(confirmation.title == "\(command.title) — 3 Devices")
        }
    }

    @Test("The confirmation carries the choice, for Restart only")
    func confirmationNotifies() {
        let plan = MDMCommand.restartComputer.plan(for: [mac], on: .jamfPro)
        let asking = MDMCommand.Confirmation(.restartComputer, plan: plan, on: .jamfPro, connectionName: nil, notifyingUser: true)
        #expect(asking.notifiesUser)
        #expect(asking.message == MDMCommand.restartComputer.consequence(on: .jamfPro, notifyingUser: true))
        let plain = MDMCommand.Confirmation(.restartComputer, plan: plan, on: .jamfPro, connectionName: nil)
        #expect(!plain.notifiesUser)
        let shutDown = MDMCommand.Confirmation(.shutDownComputer, plan: MDMCommand.shutDownComputer.plan(for: [mac], on: .jamfPro),
                                               on: .jamfPro, connectionName: nil, notifyingUser: true)
        #expect(!shutDown.notifiesUser)
    }

    @Test("A Mac without a management ID is left out, also over the Platform API; mobile devices aren’t meant")
    func plan() {
        for overPlatformAPI in [false, true] {
            let plan = MDMCommand.restartComputer.plan(for: [mac, macWithoutID, iPad], on: .jamfPro, overPlatformAPI: overPlatformAPI)
            #expect(plan.receiving == [mac])
            #expect(plan.skipped.map(\.reason) == [.noManagementID, .notApplicable(.mobileDevice)])
        }
    }

    @Test("Restart: v2/mdm/commands with the management IDs, no notifyUser unless asked",
          arguments: [false, true])
    func restart(overPlatformAPI: Bool) async throws {
        let server = MockServer { _ in .json(201, #"[{"id":"1","href":"/api/v2/mdm/commands/1"}]"#) }
        let client = try overPlatformAPI ? gateway(server) : direct(server)
        let result = try await client.send(.restartComputer, to: [mac, iPad], approval: nil)
        #expect(result.sent == [mac])
        let request = try #require(server.requests.only)
        #expect(request.method == "POST")
        #expect(request.path == (overPlatformAPI ? "/pro/v2/mdm/commands" : "/api/v2/mdm/commands"))
        #expect(managementIDs(request) == ["M-7"])
        #expect(commandData(request) == ["commandType": "RESTART_DEVICE"])
    }

    @Test("Restart asking the user sends notifyUser true")
    func restartNotifying() async throws {
        let server = MockServer { _ in .json(201, "[]") }
        _ = try await direct(server).send(.restartComputer, to: [mac], approval: nil, notifyingUser: true)
        #expect(commandData(try #require(server.requests.only)) == ["commandType": "RESTART_DEVICE", "notifyUser": true])
    }

    @Test("Shut Down: SHUT_DOWN_DEVICE, never notifyUser", arguments: [false, true])
    func shutDown(overPlatformAPI: Bool) async throws {
        let server = MockServer { _ in .json(201, "[]") }
        let client = try overPlatformAPI ? gateway(server) : direct(server)
        let result = try await client.send(.shutDownComputer, to: [mac], approval: nil, notifyingUser: true)
        #expect(result.sent == [mac])
        let request = try #require(server.requests.only)
        #expect(request.path == (overPlatformAPI ? "/pro/v2/mdm/commands" : "/api/v2/mdm/commands"))
        #expect(commandData(request) == ["commandType": "SHUT_DOWN_DEVICE"])
    }

    @Test("Mobile Restart over the Platform API still uses the device actions and never notifyUser")
    func mobileUnchanged() async throws {
        let server = MockServer { request in
            request.path.hasSuffix("/devices/v1/devices")
                ? .json(200, #"{"results":[{"id":"p-1","serialNumber":"ZZTESTIPD002"}]}"#) : .json(200, "{}")
        }
        _ = try await gateway(server).send(.restartMobile, to: [iPad], approval: nil, notifyingUser: true)
        #expect(server.requests.map(\.path) == ["/devices/v1/devices", "/device-actions/v1/devices/p-1/restart"])
    }

    @Test("A refusal names both privileges")
    func refused() async throws {
        let server = MockServer { _ in .json(403, #"{"httpStatus":403,"errors":[]}"#) }
        let result = try await direct(server).send(.shutDownComputer, to: [mac], approval: nil)
        #expect(result.problems?.contains("Send Computer Shut Down Command") == true)
        #expect(result.problems?.contains("View MDM command information in Jamf Pro API") == true)
    }

    @Test("Jamf School refuses them before sending")
    func school() async throws {
        let server = MockServer { _ in .json(200, "{}") }
        let client = try JamfSchool.Client(address: "school.jamfcloud.com", networkID: "999001", apiKey: "KEY",
                                           recorder: RequestRecorder(session: server.session, log: nil),
                                           sleep: { _ in }, random: { 0 })
        let target = MDMCommand.Target.jamfSchool(serial: "ZZTESTMAC001", udid: "UDID-1", kind: .computer)
        await #expect(throws: MDMCommand.Refusal.self) {
            _ = try await client.send(.restartComputer, to: [target], approval: nil)
        }
        #expect(server.requests.isEmpty)
    }
}

// MARK: - User-Agent

@Suite("User-Agent (1.15.0)")
struct UserAgentFormatTests {

    @Test("Name percent-encoded, a slash, the version, then JTKit’s own")
    func format() {
        #expect(JTKit.userAgent(info: ["CFBundleName": "Serial Number Reader", "CFBundleShortVersionString": "1.7.2"])
                == "Serial%20Number%20Reader/1.7.2 JTKit/\(JTKit.version)")
        #expect(JTKit.userAgent(info: ["CFBundleName": "Checkpoint", "CFBundleShortVersionString": "2.12.0"])
                == "Checkpoint/2.12.0 JTKit/\(JTKit.version)")
    }

    @Test("Without a bundle name: the process name; without a version: 0")
    func missing() {
        #expect(JTKit.userAgent(info: [:], processName: "xctest") == "xctest/0 JTKit/\(JTKit.version)")
        #expect(JTKit.userAgent(info: ["CFBundleName": "  "], processName: "Some Tool") == "Some%20Tool/0 JTKit/\(JTKit.version)")
        #expect(JTKit.userAgent(info: [:], processName: "") == "JTKit/0 JTKit/\(JTKit.version)")
    }

    @Test("Separators and other characters a token can’t hold are encoded too")
    func encoding() {
        #expect(JTKit.productToken("A/B (C) 100%") == "A%2FB%20%28C%29%20100%25")
        #expect(JTKit.productToken("Café") == "Caf%C3%A9")
        #expect(JTKit.productToken("Jamf-Migrator_1.0") == "Jamf-Migrator_1.0")
    }

    @Test("The shared value has the form, with this version of JTKit")
    func shared() {
        #expect(JTKit.userAgent.hasSuffix(" JTKit/\(JTKit.version)"))
        #expect(!JTKit.userAgent.split(separator: " ")[0].contains(" "))
        #expect(JTKit.userAgent.split(separator: " ").count == 2)
    }
}

// MARK: - The header on every kind of request

@Suite("User-Agent and Accept on every request")
@MainActor
struct RequestHeaderTests {

    /// Every request a fake server saw carried JTKit’s User-Agent.
    private func allCarryUserAgent(_ server: MockServer) -> Bool {
        !server.requests.isEmpty && server.requests.allSatisfy { $0.header("User-Agent") == JTKit.userAgent }
    }

    @Test("Jamf Pro API, Classic and Platform API reads, with the Accept they ask for")
    func jamf() async throws {
        let server = MockServer { _ in .json(200, #"{"results":[]}"#) }
        let pro = try direct(server)
        _ = try? await pro.json("pro/v1/departments")
        _ = try? await pro.send(HTTPRequest(path: "proclassic/computers"))
        _ = try? await pro.classicGroups(.computer)
        let platform = try gateway(server)
        _ = try? await platform.json("pro/v1/departments")
        #expect(allCarryUserAgent(server))
        #expect(server.requests.map { $0.header("Accept") } == ["application/json", "application/xml", "application/json",
                                                                 "application/json"])
    }

    @Test("A Mac command carries it too")
    func command() async throws {
        let server = MockServer { _ in .json(201, "[]") }
        _ = try await direct(server).send(.restartComputer, to: [mac], approval: nil)
        #expect(allCarryUserAgent(server))
        #expect(server.requests.only?.header("Accept") == "application/json")
    }

    @Test("Jamf sign-in, Platform API and Jamf Pro (client and password), with Accept JSON")
    func jamfSignIn() async throws {
        let server = MockServer { request in
            request.path == "/api/v1/auth/token"
                ? .json(200, #"{"token":"t","expires":"2099-01-15T08:30:00.000Z"}"#)
                : .json(200, tokenJSON("t"))
        }
        let recorder = RequestRecorder(session: server.session, log: nil)
        let connections = [
            Connection(name: "Platform", service: .jamfPlatform, clientID: "client-1"),
            Connection(name: "Pro", service: .jamfPro, signIn: .apiClient, serverURL: "https://jamf.example.com", clientID: "client-2"),
            Connection(name: "Pro user", service: .jamfPro, signIn: .usernamePassword, serverURL: "https://jamf.example.com",
                       username: "admin"),
        ]
        for connection in connections {
            _ = try await JamfPlatform.TokenProvider(connection: connection, secret: { "s" }, recorder: recorder).token()
        }
        #expect(server.requests.count == 3)
        #expect(allCarryUserAgent(server))
        #expect(server.requests.allSatisfy { $0.header("Accept") == "application/json" })
    }

    @Test("Jamf School")
    func school() async throws {
        let server = MockServer { _ in .json(200, #"{"code":200,"devices":[]}"#) }
        let client = try JamfSchool.Client(address: "school.jamfcloud.com", networkID: "999001", apiKey: "KEY",
                                           recorder: RequestRecorder(session: server.session, log: nil),
                                           sleep: { _ in }, random: { 0 })
        _ = try? await client.fleet()
        #expect(allCarryUserAgent(server))
        #expect(server.requests.allSatisfy { $0.header("Accept") == "application/json" })
    }

    @Test("Apple Business: sign-in and a read")
    func apple() async throws {
        let rig = AppleRig(Apple.server { $0.path.contains("orgDevices") ? .json(200, #"{"data":null}"#) : nil })
        _ = try? await rig.client.device(serial: "ZZTESTMAC001")
        #expect(!rig.signIns.isEmpty && !rig.api.isEmpty)
        #expect(allCarryUserAgent(rig.server))
    }

    @Test("Entra sign-in and a Graph read")
    func entra() async throws {
        let server = MockServer { request in
            request.path.hasSuffix("/token") ? .json(200, tokenJSON("t", expiresIn: 3599)) : .json(200, #"{"value":[]}"#)
        }
        let tokens = try Graph.TokenProvider(tenantID: "c0ffee00-0000-0000-0000-000000000000",
                                             clientID: "e445f0a6-0000-0000-0000-000000000000", secret: { "s" },
                                             recorder: RequestRecorder(session: server.session, log: nil))
        let client = Graph.Client(tokens: tokens, access: .application,
                                  recorder: Graph.recorder(session: server.session, log: nil, connection: "Contoso"),
                                  sleep: { _ in }, random: { 0 })
        _ = try? await client.getRaw("deviceManagement/managedDevices", version: .v1)
        #expect(server.requests.count == 2)
        #expect(allCarryUserAgent(server))
    }

    @Test("AppleReleases sends JTKit’s by default, and a value given as it is")
    func appleReleases() async throws {
        let server = MockServer { _ in .json(200, "{}") }
        let recorder = RequestRecorder(session: server.session, log: nil)
        _ = try? await AppleReleases.Client(recorder: recorder, sleep: { _ in }).catalog([.macOS])
        #expect(allCarryUserAgent(server))
        let custom = MockServer { _ in .json(200, "{}") }
        _ = try? await AppleReleases.Client(recorder: RequestRecorder(session: custom.session, log: nil),
                                            userAgent: "Tool/1", sleep: { _ in }).catalog([.macOS])
        #expect(!custom.requests.isEmpty && custom.requests.allSatisfy { $0.header("User-Agent") == "Tool/1" })
    }
}

// MARK: - Jamf Pro 11.32 inventory fields

@Suite("Awaiting configuration, Lockdown Mode, Return to Service")
struct InventoryFields1132Tests {

    private func computer(_ json: String) throws -> JamfPro.Computer {
        try JSONDecoder().decode(JamfPro.Computer.self, from: Data(json.utf8))
    }

    private func mobile(_ json: String) throws -> JamfPro.MobileDevice {
        try JSONDecoder().decode(JamfPro.MobileDevice.self, from: Data(json.utf8))
    }

    @Test("A Mac: general and security sections")
    func mac() throws {
        let mac = try computer(#"{"id":"1","general":{"awaitingConfiguration":true},"security":{"lockdownModeEnabled":false}}"#)
        #expect(mac.general?.awaitingConfiguration == true)
        #expect(mac.security?.lockdownModeEnabled == false)
    }

    @Test("A mobile device: general and security sections")
    func mobileDevice() throws {
        let device = try mobile(#"{"mobileDeviceId":"2","general":{"awaitingConfiguration":false,"returnToServiceEnabled":true},"security":{"lockdownModeEnabled":true}}"#)
        #expect(device.general?.awaitingConfiguration == false)
        #expect(device.general?.returnToServiceEnabled == true)
        #expect(device.security?.lockdownModeEnabled == true)
    }

    @Test("Null or missing is unknown, never false")
    func unknown() throws {
        let mac = try computer(#"{"general":{"awaitingConfiguration":null},"security":{"lockdownModeEnabled":null}}"#)
        #expect(mac.general?.awaitingConfiguration == nil)
        #expect(mac.security?.lockdownModeEnabled == nil)
        let device = try mobile(#"{"general":{},"security":{}}"#)
        #expect(device.general?.awaitingConfiguration == nil)
        #expect(device.general?.returnToServiceEnabled == nil)
        #expect(device.security?.lockdownModeEnabled == nil)
    }
}

// MARK: - Apple audit events

@Suite("Apple audit events: category and subject type")
@MainActor
struct AuditEventFieldsTests {

    @Test("Read raw, also values JTKit doesn’t know; absent is nil")
    func fields() async throws {
        let rig = AppleRig(Apple.server { request in
            request.path == "/v1/auditEvents" ? .json(200, #"""
                {"data":[{"id":"1","attributes":{"eventDateTime":"2026-11-01T00:00:00Z","type":"WEBHOOK_CREATED","category":"WEBHOOK_ACTIVITY","subjectType":"WEBHOOK"}},
                         {"id":"2","attributes":{"eventDateTime":"2026-10-01T00:00:00Z","type":"ROLE_UPDATED","category":"SOMETHING_NEW","subjectType":"ROLE"}},
                         {"id":"3","attributes":{"eventDateTime":"2026-09-01T00:00:00Z","type":"DEVICE_IS_ERASED"}}],
                 "meta":{"paging":{}}}
                """#) : nil
        })
        let page = try await rig.client.auditEvents(serial: "c02", start: Date(timeIntervalSince1970: 1_700_000_000),
                                                    end: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(page.events.map(\.category) == ["WEBHOOK_ACTIVITY", "SOMETHING_NEW", nil])
        #expect(page.events.map(\.subjectType) == ["WEBHOOK", "ROLE", nil])
    }
}
