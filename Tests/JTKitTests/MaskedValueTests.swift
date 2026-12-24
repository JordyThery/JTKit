import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// Values the Blueprints API returns masked (2.2.0): the shared check, and the
// demo server behaving as Jamf Pro 11.34.1 did. Made-up data only.

private let mask = "**********"
private let group = DemoSamples.platformGroups[0].id

private func wifi(identifier: String = "com.example.zz.wifi", name: String = "ZZ Office Wi-Fi",
                  password: String? = "zz-secret-1", eap: String? = nil) -> String {
    var members = [#""payloadType":"com.apple.wifi.managed""#, #""payloadIdentifier":"\#(identifier)""#,
                   #""payloadDisplayName":"\#(name)""#, #""SSID_STR":"ZZ Office""#, #""SetupModes":["System"]"#]
    if let password { members.append(#""Password":"\#(password)""#) }
    if let eap { members.append(#""EAPClientConfiguration":{"UserName":"\#(eap)","UserPassword":"\#(eap)","OuterIdentity":"\#(eap)","AcceptEAPTypes":[25]}"#) }
    return "{" + members.joined(separator: ",") + "}"
}

private func profile(_ payloads: String...) -> String {
    #"{"identifier":"com.jamf.ddm-configuration-profile","configuration":{"payloadDisplayName":"ZZ Profile","payloadContent":[\#(payloads.joined(separator: ","))]}}"#
}

private let passcode = #"{"identifier":"com.jamf.ddm.passcode-settings","configuration":{"MinimumLength":{"Included":true,"Value":6}}}"#

private func steps(_ components: String...) -> String {
    #"[{"name":"Step 1","components":[\#(components.joined(separator: ","))]}]"#
}

private func blueprintJSON(id: String, steps: String) -> String {
    #"{"id":"\#(id)","name":"ZZ Lab","created":"2026-01-01T00:00:00.000Z","updated":"2026-01-01T00:00:00.000Z","scope":{"deviceGroups":["\#(group)"]},"deploymentState":{"state":"NOT_DEPLOYED"},"steps":\#(steps)}"#
}

private func json(_ text: String) throws -> LosslessJSON { try LosslessJSON(data: Data(text.utf8)) }

private func demoClient(_ server: DemoJamfPlatformServer) throws -> JamfPlatform.Blueprints {
    let network = DemoNetwork(servers: [DemoSamples.platformHost: server])
    let recorder = RequestRecorder(session: network.session, log: nil, service: "Jamf Platform API", connection: "Contoso (Demo)")
    let client = try JamfPlatform.Client(connection: .demoJamfPlatform, secret: { "demo-secret" }, recorder: recorder,
                                         sleep: { _ in })
    return JamfPlatform.Blueprints(client: client)
}

@Suite("Masked values in Blueprints")
struct MaskedValueTests {
    @Test("Only a string of four or more asterisks alone is a mask")
    func isMask() {
        for text in ["****", mask] { #expect(JamfPlatform.MaskedValues.isMask(text), "\(text)") }
        for text in ["", "*", "***", "zz**pass**", "**** ****", "*****x", " ****"] {
            #expect(!JamfPlatform.MaskedValues.isMask(text), "\(text)")
        }
    }

    @Test("Each mask in a configuration profile payload is found by step, payload type and key, without its value")
    func locations() throws {
        let text = #"[{"name":"Step 1","components":[\#(passcode)]},{"name":"Step 2","components":[\#(profile(wifi(password: mask, eap: mask)))]}]"#
        let found = JamfPlatform.MaskedValues.locations(inSteps: try json(text))
        #expect(found.map(\.key) == ["Password", "EAPClientConfiguration.UserName",
                                     "EAPClientConfiguration.UserPassword", "EAPClientConfiguration.OuterIdentity"])
        let first = try #require(found.first)
        #expect(first.stepIndex == 1 && first.stepName == "Step 2" && first.componentIndex == 0 && first.payloadIndex == 0)
        #expect(first.payloadType == "com.apple.wifi.managed" && first.payloadIdentifier == "com.example.zz.wifi")
        #expect(first.payloadName == "ZZ Office Wi-Fi")
        #expect(first.path.pathString == "steps[1].components[0].configuration.payloadContent[0].Password")
        #expect(!String(describing: found).contains(mask), "no value in a location")
    }

    @Test("Other components, real values and some asterisks in a text aren’t masks")
    func notMasks() throws {
        let otherComponent = #"{"identifier":"com.jamf.ddm.zz","configuration":{"Secret":"\#(mask)"}}"#
        let text = steps(otherComponent, profile(wifi(password: "zz**pass**"), wifi(identifier: "com.example.zz.other", password: "zz-real")))
        #expect(JamfPlatform.MaskedValues.locations(inSteps: try json(text)).isEmpty)
        #expect(JamfPlatform.MaskedValues.locations(inSteps: nil).isEmpty)
        let detail = try JamfPlatform.BlueprintDetail(data: Data(blueprintJSON(id: "zz-1", steps: steps(profile(wifi(password: mask)))).utf8))
        #expect(detail.maskedValues.map(\.key) == ["Password"])
    }

    @Test("A payload without a display name is named by its type")
    func payloadName() {
        let location = JamfPlatform.MaskedValues.Location(stepIndex: 0, stepName: nil, componentIndex: 0, payloadIndex: 0,
                                                          payloadType: "com.apple.wifi.managed", payloadIdentifier: nil,
                                                          payloadDisplayName: " ", keyPath: [.key("Password")])
        #expect(location.payloadName == "com.apple.wifi.managed")
    }
}

@Suite("Demo Blueprints server: masked values")
struct DemoMaskedValueTests {
    private func server(_ steps: String) throws -> (DemoJamfPlatformServer, JamfPlatform.Blueprints, String) {
        let id = DemoSamples.uuid(0xb9a1)
        let server = DemoJamfPlatformServer(blueprints: [])
        server.add([try #require(try json(blueprintJSON(id: id, steps: steps)).objectValue)])
        return (server, try demoClient(server), id)
    }

    private func storedPassword(_ server: DemoJamfPlatformServer, _ id: String, payload: Int = 0, step: Int = 0, component: Int = 0) -> String? {
        server.blueprint(id: id)?["steps"]?[step]?["components"]?[component]?["configuration"]?["payloadContent"]?[payload]?["Password"]?.stringValue
    }

    @Test("A read masks the Wi-Fi password and the EAP user name, password and outer identity")
    func readMasks() async throws {
        let (server, blueprints, id) = try server(steps(profile(wifi(eap: "zz-eap"))))
        let detail = try await blueprints.detail(id: id)
        #expect(detail.maskedValues.map(\.key) == ["Password", "EAPClientConfiguration.UserName",
                                                   "EAPClientConfiguration.UserPassword", "EAPClientConfiguration.OuterIdentity"])
        #expect(!String(decoding: detail.rawData, as: UTF8.self).contains("zz-secret-1"))
        #expect(storedPassword(server, id) == "zz-secret-1", "the server keeps the real value")
    }

    @Test("The mask sent back with the same identifier keeps the stored value, also with other changes around it")
    func sameIdentifier() async throws {
        let (server, blueprints, id) = try server(steps(profile(wifi())))
        let read = try await blueprints.detail(id: id)
        // as read
        try await blueprints.patchSteps(id: id, steps: try #require(read.steps))
        #expect(storedPassword(server, id) == "zz-secret-1")
        // another setting changed, and a component added before and after it
        let changed = steps(passcode, profile(wifi(name: "ZZ Office Wi-Fi 2", password: mask)), passcode)
        try await blueprints.patchSteps(id: id, steps: try json(changed))
        #expect(storedPassword(server, id, component: 1) == "zz-secret-1")
        // a new value replaces it
        try await blueprints.patchSteps(id: id, steps: try json(steps(profile(wifi(password: "zz-secret-2")))))
        #expect(storedPassword(server, id) == "zz-secret-2")
    }

    @Test("The mask is refused with a new identifier, in a payload that never had the value and in a new Blueprint")
    func refused() async throws {
        let (server, blueprints, id) = try server(steps(profile(wifi(), wifi(identifier: "com.example.zz.open", password: nil))))
        for body in [steps(profile(wifi(identifier: "com.example.zz.new", password: mask))),
                     steps(profile(wifi(), wifi(identifier: "com.example.zz.open", password: mask)))] {
            await #expect {
                try await blueprints.patchSteps(id: id, steps: try json(body))
            } throws: { error in
                let error = error as? JamfPlatform.APIError
                return error?.status == 400 && error?.body?.errors.first?.code == "VALIDATION_FAILURE"
            }
        }
        #expect(storedPassword(server, id) == "zz-secret-1", "nothing changed")
        await #expect {
            _ = try await blueprints.create(name: "ZZ New", description: nil, deviceGroups: [group],
                                            steps: try json(steps(profile(wifi(password: mask)))).arrayValue ?? [])
        } throws: { error in (error as? JamfPlatform.APIError)?.status == 400 }
        #expect(server.createCount == 0)
    }

    @Test("Leaving the key out deletes the stored value")
    func leftOut() async throws {
        let (server, blueprints, id) = try server(steps(profile(wifi())))
        try await blueprints.patchSteps(id: id, steps: try json(steps(profile(wifi(password: nil)))))
        #expect(storedPassword(server, id) == nil)
        // and a mask sent afterwards has nothing to keep
        await #expect(throws: JamfPlatform.APIError.self) {
            try await blueprints.patchSteps(id: id, steps: try json(steps(profile(wifi(password: mask)))))
        }
    }
}

@Suite("Permissions named on a refused request (2.2.0)")
struct NamingPermissionsTests {
    private func client(_ server: MockServer, direct: Bool = false) throws -> JamfPlatform.Client {
        direct
            ? try JamfPlatform.Client(baseURL: URL(string: "https://zz.jamfcloud.com")!, scope: .organization, server: .jamfPro,
                                      tokens: FixedToken("tok"), recorder: RequestRecorder(session: server.session, log: nil), sleep: { _ in })
            : try JamfPlatform.Client(baseURL: URL(string: "https://us.api.jamfcloud.com")!,
                                      scope: .environment("6f2b3c1d-0000-4000-8000-000000000001"), tokens: FixedToken("tok"),
                                      recorder: RequestRecorder(session: server.session, log: nil), sleep: { _ in })
    }

    @Test("Listing categories over the Platform API names categories:read and self-service:read")
    func categories() async throws {
        let server = MockServer { _ in .json(403, #"{"httpStatus":403,"errors":[{"code":"BAD_PERMISSIONS"}]}"#) }
        let platform = try client(server)
        await #expect {
            _ = try await platform.naming(permissions: JamfPlatform.Permission.categoriesListReads) {
                try await platform.allPages("pro/v1/categories", privilege: .readCategories) { $0["name"]?.stringValue }
            }
        } throws: { error in
            let error = error as? JamfPlatform.APIError
            let hint = error?.standardHints.joined() ?? ""
            return error?.permissions == ["categories:read", "self-service:read"]
                && hint.contains("“categories:read” and “self-service:read” permissions")
        }
        // a direct connection names the Jamf Pro privilege only
        let direct = try client(server, direct: true)
        await #expect {
            _ = try await direct.naming(permissions: JamfPlatform.Permission.categoriesListReads) {
                try await direct.allPages("api/v1/categories", privilege: .readCategories) { $0["name"]?.stringValue }
            }
        } throws: { error in
            let error = error as? JamfPlatform.APIError
            return error?.permissions == [] && error?.privileges == [.readCategories]
        }
    }

    @Test("An answer passes through unchanged")
    func passesThrough() async throws {
        let server = MockServer { _ in .json(200, #"{"totalCount":1,"results":[{"id":"1","name":"ZZ Apps"}]}"#) }
        let platform = try client(server)
        let names = try await platform.naming(permissions: JamfPlatform.Permission.categoriesListReads) {
            try await platform.allPages("pro/v1/categories", privilege: .readCategories) { $0["name"]?.stringValue }
        }
        #expect(names == ["ZZ Apps"])
    }
}
