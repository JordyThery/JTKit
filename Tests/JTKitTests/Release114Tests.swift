import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// 1.14.0: the changes that came back from Muster’s copy of JTKit.

private let gateway = URL(string: "https://eu.api.jamfcloud.com")!
private let environmentID = "00000000-0000-4000-8000-0000000000e7"
private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let maintenancePage = "<!DOCTYPE html><html><head><style>body { background: #f3f3f3; }</style></head><body>Temporarily unavailable</body></html>"

/// A clock the tests move by hand.
private final class Clock: Sendable {
    private let current = Locked(start)
    var now: Date { current.value }
    func advance(_ seconds: TimeInterval) { current.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

private func httpClient(_ server: MockServer, clock: Clock = Clock(), rules: RetryRules = .standard,
                        availability: JamfAvailability? = nil) -> HTTPClient {
    let client = HTTPClient(baseURL: gateway, tokens: FixedToken("tok"), recorder: RequestRecorder(session: server.session, log: nil),
                            rules: rules, sleep: { _ in }, random: { 0 }, now: { clock.now })
    if let availability { client.useAvailability(availability) }
    return client
}

private func platformClient(_ server: MockServer) throws -> JamfPlatform.Client {
    try JamfPlatform.Client(baseURL: gateway, scope: .environment(environmentID), tokens: FixedToken("tok"),
                            recorder: RequestRecorder(session: server.session, log: nil), sleep: { _ in }, random: { 0 })
}

/// The response of a thrown `HTTPError.status`, or nil.
private func thrownResponse(_ body: () async throws -> Void) async -> HTTPResponse? {
    do {
        try await body()
    } catch HTTPError.status(let response, _, _, _) {
        return response
    } catch {}
    return nil
}

@Suite("1.14.0: sensitive requests and redaction")
struct SensitiveRequests114Tests {
    @Test("The Platform API sign-in, a LAPS audit and the newly sensitive Jamf Pro paths are never recorded")
    func newPatterns() {
        for path in ["/auth/token", "https://eu.api.jamfcloud.com/auth/token",
                     "/api/v2/local-admin-password/M-7/account/admin/audit",
                     "/pro/v1/gsx-connection", "/api/v1/sso/cert", "/api/v1/smtp-server",
                     "/JSSResource/policies/id/4", "/proclassic/osxconfigurationprofiles/id/9",
                     "/JSSResource/mobiledeviceconfigurationprofiles/id/2",
                     "/pro/v1/securitycloud/connection", "/api/v1/jamf-remote-assist/session",
                     "/api/v1/jamf-protect/history"] {
            #expect(SensitiveRequests.isSensitive(path: path), "\(path)")
        }
    }

    @Test("The earlier patterns still match; ordinary reads don’t")
    func earlierPatterns() {
        for path in ["/api/v2/mobile-devices/12/detail", "/pro/v1/computers-inventory/7/filevault",
                     "/api/v2/local-admin-password/M-7/account/admin/password", "/api/v2/mdm/commands",
                     "/JSSResource/computercommands/command/EraseDevice", "/auth/oauth2/v2/token",
                     "/v1.0/deviceManagement/managedDevices/abc/getFileVaultKey"] {
            #expect(SensitiveRequests.isSensitive(path: path), "\(path)")
        }
        for path in ["/api/v2/mobile-devices/detail", "/api/oauth/token", "/api/v1/auth/token", "/pro/v1/policies",
                     "/JSSResource/computers/id/3", "/api/v2/local-admin-password/settings", "/blueprints/v1/blueprints"] {
            #expect(!SensitiveRequests.isSensitive(path: path), "\(path)")
        }
    }

    @Test("A script’s contents are hidden in a recorded body, in every spelling Jamf Pro uses")
    func scriptContents() throws {
        let body = #"{"results":[{"name":"Setup","scriptContents":"curl -u admin:hunter2"},{"script_contents":"pw=hunter2","script_contents_encoded":"cHc9aHVudGVyMg=="}]}"#
        let recorded = try #require(Redaction.body(Data(body.utf8), contentType: "application/json"))
        #expect(!recorded.contains("hunter2") && !recorded.contains("cHc9aHVudGVyMg=="), "\(recorded)")
        #expect(recorded.contains("Setup"))
    }

    @Test("A Keychain item can be kept on this device only; the default stays the system’s")
    func keychainThisDeviceOnly() {
        #expect(KeychainSecretStore.Accessibility.whenUnlockedThisDeviceOnly.attribute == kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        #expect(KeychainSecretStore.Accessibility.whenUnlocked.attribute == kSecAttrAccessibleWhenUnlocked)
        #expect(KeychainSecretStore(service: "com.example.test").accessibility == .systemDefault)
    }

    @Test("A Classic computer record’s general section is the device: a policy log’s Mac name is masked without its serial")
    func classicGeneralIsTheDevice() {
        let history = #"<computer_history><general><id>7</id><name>Jordan’s MacBook</name></general><policy_logs><policy_log><policy_name>Setup</policy_name></policy_log></policy_logs></computer_history>"#
        let found = IdentifierMasker.identifiers(inBody: Data(history.utf8))
        #expect(found.contains(FoundIdentifier(.device, "Jordan’s MacBook")))
        // a policy’s general section names the policy, not a device
        let policy = #"<policy><general><id>4</id><name>Install Office</name></general></policy>"#
        #expect(!IdentifierMasker.identifiers(inBody: Data(policy.utf8)).contains { $0.value == "Install Office" })
    }
}

@Suite("1.14.0: Jamf additions")
struct JamfAdditions114Tests {
    @Test("A computer’s FileVault 2 status is read from its OPERATING_SYSTEM section, next to the Disk Encryption flag")
    func fileVault2Status() throws {
        let json = #"{"id":"7","operatingSystem":{"name":"macOS","version":"26.1","fileVault2Status":"ALL_ENCRYPTED"},"diskEncryption":{"bootPartitionEncryptionDetails":{"partitionFileVault2State":"ENCRYPTED"},"fileVault2Enabled":false}}"#
        let computer = try JSONDecoder().decode(JamfPro.Computer.self, from: Data(json.utf8))
        #expect(computer.operatingSystem?.fileVault2Status == "ALL_ENCRYPTED")
        #expect(computer.operatingSystem?.version == "26.1")
        #expect(computer.diskEncryption?.fileVault2Enabled == false, "the older flag stays as Jamf sends it")
        let without = try JSONDecoder().decode(JamfPro.Computer.self, from: Data(#"{"id":"8","operatingSystem":{"name":"macOS"}}"#.utf8))
        #expect(without.operatingSystem?.fileVault2Status == nil)
    }

    @Test("The token provider keeps the scope claim of the last OAuth answer, as a string or a list")
    func tokenScope() async throws {
        let server = MockServer { _ in .json(200, #"{"access_token":"tok-1","expires_in":900,"scope":"blueprints:read devices:read"}"#) }
        let provider = try JamfPlatform.TokenProvider(connection: Connection(name: "Sandbox", service: .jamfPlatform, clientID: "client-1"),
                                                      secret: { "s" }, recorder: RequestRecorder(session: server.session, log: nil))
        #expect(await provider.scope == nil, "nothing before the first sign-in")
        _ = try await provider.token()
        #expect(await provider.scope == "blueprints:read devices:read")
        #expect(JamfPlatform.TokenProvider.scope(in: Data(#"{"scope":["a:read","b:write"]}"#.utf8)) == "a:read b:write")
        #expect(JamfPlatform.TokenProvider.scope(in: Data(#"{"token":"user","expires":"2027-01-01T00:00:00Z"}"#.utf8)) == nil)
    }

    @Test("A client’s confirmedMissing is put on every error it throws")
    func confirmedMissing() async throws {
        let server = MockServer { _ in .json(403, #"{"httpStatus":403,"errors":[{"code":"FORBIDDEN"}]}"#) }
        var client = try platformClient(server)
        client.confirmedMissing = { permissions in permissions.filter { $0 == "devices:read" } }
        do {
            _ = try await client.json("devices/v1/devices")
            Issue.record("answered")
        } catch let error as JamfPlatform.APIError {
            #expect(error.status == 403)
            #expect(error.confirmedMissing?(["devices:read", "blueprints:read"]) == ["devices:read"])
        }
        let plain = try platformClient(server)
        await #expect(throws: JamfPlatform.APIError.self) { _ = try await plain.json("devices/v1/devices") }
        do { _ = try await plain.json("devices/v1/devices") } catch let error as JamfPlatform.APIError {
            #expect(error.confirmedMissing == nil, "nil: the app doesn’t know")
        }
    }

    @Test("A permission check counts a 404 with one of its allowed codes as allowed; another 404 stays not found")
    func allowedNotFoundCodes() async throws {
        let server = MockServer { _ in .json(404, #"{"httpStatus":404,"errors":[{"code":"SEARCH_DOMAIN_NOT_SET","description":"No search domain"}]}"#) }
        let client = try platformClient(server)
        var cloud = JamfPlatform.PermissionCheck("Read Security Cloud", path: "pro/v1/securitycloud/search", permission: "security-cloud:read")
        cloud.allowedNotFoundCodes = ["SEARCH_DOMAIN_NOT_SET"]
        let other = JamfPlatform.PermissionCheck("Read something", path: "pro/v1/other", permission: "other:read")
        let results = await client.checkPermissions([cloud, other])
        #expect(results.map(\.result) == [.allowed, .notFound])
    }

    @Test("LENIENT is opt-in per request: only the mobile device list gets it, and JTKit’s own lookups stay strict")
    func lenientOptIn() async throws {
        let list = JamfPlatform.Client.lenientMobileDeviceList(HTTPRequest(path: "pro/v2/mobile-devices/detail", query: [URLQueryItem(name: "page", value: "0")]))
        #expect(list.query.contains(URLQueryItem(name: "exception-handling", value: "LENIENT")))
        #expect(JamfPlatform.Client.lenientMobileDeviceList(HTTPRequest(path: "/api/v2/mobile-devices/detail")).query.map(\.name) == ["exception-handling"])
        // not the per-device detail (the unlock token), not a write, not when the request already says
        #expect(JamfPlatform.Client.lenientMobileDeviceList(HTTPRequest(path: "pro/v2/mobile-devices/12/detail")).query.isEmpty)
        #expect(JamfPlatform.Client.lenientMobileDeviceList(HTTPRequest(method: "POST", path: "pro/v2/mobile-devices/detail")).query.isEmpty)
        let strict = HTTPRequest(path: "pro/v2/mobile-devices/detail", query: [URLQueryItem(name: "exception-handling", value: "STRICT")])
        #expect(JamfPlatform.Client.lenientMobileDeviceList(strict).query == strict.query)

        // a lookup by serial matches on the hardware section, so it never asks for LENIENT
        let server = MockServer { _ in .json(200, #"{"totalCount":0,"results":[]}"#) }
        _ = try await platformClient(server).mobileDevice(serial: "ZZTESTIPD001")
        let sent = try #require(server.requests.first)
        #expect(sent.queryValue("exception-handling") == nil)
    }
}

@Suite("1.14.0: retries without an availability stay as in 1.13.2")
struct RetriesWithoutAvailabilityTests {
    @Test("A 503 is still retried for a read, and a web page never becomes the thrown error’s body")
    func webPageStripped() async throws {
        let server = MockServer { _ in MockResponse(status: 503, headers: ["Content-Type": "text/html"], body: Data(maintenancePage.utf8)) }
        let response = await thrownResponse { _ = try await httpClient(server).send(HTTPRequest(path: "devices/v1/devices")) }
        #expect(server.requests.count == 4, "retried as before")
        #expect(response?.status == 503 && response?.data.isEmpty == true)
    }

    @Test("A JSON server error keeps its body; a 4xx web page too")
    func jsonKept() async throws {
        let json = #"{"httpStatus":500,"errors":[{"code":"INTERNAL"}]}"#
        let server = MockServer { _ in .json(500, json) }
        let response = await thrownResponse { _ = try await httpClient(server).send(HTTPRequest(path: "devices/v1/devices")) }
        #expect(server.requests.count == 4)
        #expect(response.map { String(decoding: $0.data, as: UTF8.self) } == json)
        let page = MockServer { _ in MockResponse(status: 404, headers: ["Content-Type": "text/html"], body: Data("<html>Not here</html>".utf8)) }
        let notFound = await thrownResponse { _ = try await httpClient(page).send(HTTPRequest(path: "devices/v1/devices")) }
        #expect(notFound?.data.isEmpty == false)
    }

    @Test("Declaration Reporting’s 503 is retried as before without an availability")
    func throttleRetried() async throws {
        let server = MockServer { _ in .json(503, "{}") }
        _ = await thrownResponse { _ = try await httpClient(server).send(HTTPRequest(path: "ddm/report/v1/declarations")) }
        #expect(server.requests.count == 4)
    }

    @Test("Being offline is a network drop by default; the rules can make it final")
    func offline() async throws {
        let server = MockServer { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: HTTPError.self) { _ = try await httpClient(server).send(HTTPRequest(path: "devices/v1/devices")) }
        #expect(server.requests.count == 4)
        #expect(RetryRules.standard.offlineIsADrop)

        let final = MockServer { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: HTTPError.self) {
            _ = try await httpClient(final, rules: RetryRules(offlineIsADrop: false)).send(HTTPRequest(path: "devices/v1/devices"))
        }
        #expect(final.requests.count == 1, "offline is final: no waits")
        // other drops are still retried under those rules
        let dropped = MockServer { _ in throw URLError(.networkConnectionLost) }
        await #expect(throws: HTTPError.self) {
            _ = try await httpClient(dropped, rules: RetryRules(offlineIsADrop: false)).send(HTTPRequest(path: "devices/v1/devices"))
        }
        #expect(dropped.requests.count == 4)
        #expect(RetryRules(everyNetworkErrorIsADrop: true, offlineIsADrop: false).isDrop(.notConnectedToInternet))
    }
}

@Suite("1.14.0: the shared unavailable state")
struct JamfAvailability114Tests {
    @Test("Holds grow 30, 60, 120, 180 seconds; a real answer resets; the first read after a hold is the probe, the rest wait for it")
    func stateMachine() {
        let availability = JamfAvailability()
        #expect(availability.admit(now: start) == .proceed && !availability.snapshot.isUnavailable)
        availability.noteUnavailable(now: start)
        #expect(availability.snapshot.holdUntil == start.addingTimeInterval(30) && availability.snapshot.outages == 1)
        #expect(availability.admit(now: start.addingTimeInterval(10)) == .held(until: start.addingTimeInterval(30)))
        #expect(availability.admit(now: start.addingTimeInterval(31)) == .probe && availability.snapshot.isProbing)
        #expect(availability.admit(now: start.addingTimeInterval(31)) == .held(until: start.addingTimeInterval(35)))
        availability.noteUnavailable(now: start.addingTimeInterval(31))
        #expect(availability.snapshot.holdUntil == start.addingTimeInterval(91) && availability.snapshot.outages == 2 && !availability.snapshot.isProbing)
        availability.noteUnavailable(now: start.addingTimeInterval(91))
        #expect(availability.snapshot.holdUntil == start.addingTimeInterval(211))
        availability.noteUnavailable(now: start.addingTimeInterval(211))
        availability.noteUnavailable(now: start.addingTimeInterval(400))
        #expect(availability.snapshot.holdUntil == start.addingTimeInterval(580), "180 s from the fourth time on")
        availability.noteAnswered()
        #expect(availability.snapshot == JamfAvailability.Snapshot() && availability.admit(now: start.addingTimeInterval(401)) == .proceed)
        availability.noteUnavailable(now: start)
        #expect(availability.admit(now: start.addingTimeInterval(31)) == .probe)
        availability.probeEnded()
        #expect(!availability.snapshot.isProbing && availability.snapshot.isUnavailable)
        #expect(availability.admit(now: start.addingTimeInterval(31)) == .probe)
    }

    @Test("A 503, or a web page on any server error, counts as unavailable; a JSON 500 doesn’t")
    func recognition() {
        #expect(JamfAvailability.isUnavailableAnswer(status: 503, contentType: "application/json", body: Data("{}".utf8)))
        #expect(JamfAvailability.isUnavailableAnswer(status: 502, contentType: "text/html; charset=utf-8", body: Data()))
        #expect(JamfAvailability.isUnavailableAnswer(status: 500, contentType: nil, body: Data("  <html>".utf8)))
        #expect(!JamfAvailability.isUnavailableAnswer(status: 500, contentType: "application/json", body: Data(#"{"httpStatus":500}"#.utf8)))
        #expect(!JamfAvailability.isUnavailableAnswer(status: 200, contentType: "text/html", body: Data("<html>".utf8)))
        #expect(JamfAvailability.isThrottle(path: "/ddm/report/v1/declarations", status: 503))
        #expect(!JamfAvailability.isThrottle(path: "ddm/report/v1/declarations", status: 500))
        #expect(!JamfAvailability.isThrottle(path: "devices/v1/devices", status: 503))
    }

    @Test("With an availability: a maintenance page isn’t retried, is thrown without its body, and holds the next read unsent; a write isn’t held")
    func holdsReads() async throws {
        let server = MockServer { _ in MockResponse(status: 503, headers: ["Content-Type": "text/html"], body: Data(maintenancePage.utf8)) }
        let clock = Clock()
        let availability = JamfAvailability()
        let changes = Counter()
        availability.onChange { _ in _ = changes.next() }
        let client = httpClient(server, clock: clock, availability: availability)
        let response = await thrownResponse { _ = try await client.send(HTTPRequest(path: "devices/v1/devices")) }
        #expect(response?.status == 503 && response?.data.isEmpty == true)
        #expect(server.requests.count == 1, "not tried again")
        #expect(availability.snapshot.isUnavailable)
        await #expect(throws: JamfUnavailable(until: start.addingTimeInterval(30))) {
            _ = try await client.send(HTTPRequest(path: "devices/v1/devices"))
        }
        #expect(server.requests.count == 1, "held: nothing sent")
        _ = await thrownResponse { _ = try await client.send(HTTPRequest(method: "POST", path: "devices/v1/devices/1/actions")) }
        #expect(server.requests.count == 2, "a write goes")
        #expect(availability.snapshot.outages == 2 && availability.snapshot.holdUntil == start.addingTimeInterval(60),
                "its maintenance page marks the connection again, for longer")

        // the hold ends: one probe goes, its answer opens the gate
        server.respond { _ in .json(200, "{}") }
        clock.advance(61)
        _ = try await client.send(HTTPRequest(path: "devices/v1/devices"))
        #expect(!availability.snapshot.isUnavailable && changes.next() > 1)
    }

    @Test("With an availability: Declaration Reporting’s 503 is thrown at once as busy, and the connection isn’t marked")
    func throttle() async throws {
        let server = MockServer { _ in .json(503, #"{"httpStatus":503}"#) }
        let availability = JamfAvailability()
        let response = await thrownResponse {
            _ = try await httpClient(server, availability: availability).send(HTTPRequest(path: "ddm/report/v1/declarations"))
        }
        #expect(response?.status == 503 && server.requests.count == 1)
        #expect(!availability.snapshot.isUnavailable)
    }

    @Test("With an availability: a JSON 500 is still retried and doesn’t mark the connection")
    func jsonServerError() async throws {
        let server = MockServer { _ in .json(500, #"{"httpStatus":500}"#) }
        let availability = JamfAvailability()
        _ = await thrownResponse { _ = try await httpClient(server, availability: availability).send(HTTPRequest(path: "devices/v1/devices")) }
        #expect(server.requests.count == 4 && !availability.snapshot.isUnavailable)
    }

    @Test("A held read says when the next try is, without naming an app")
    func heldText() {
        let text = JamfUnavailable(until: start).localizedDescription
        #expect(text.hasPrefix("Jamf is temporarily unavailable. The next try is at "))
    }
}

@Suite("1.14.0: test support and demo data")
struct TestSupportAndDemo114Tests {
    @Test("A mock answer with a delay comes later, and another request runs meanwhile")
    func mockDelay() async throws {
        let server = MockServer { request in
            var response = MockResponse.json(200, #"{"path":"\#(request.path)"}"#)
            if request.path.hasSuffix("/slow") { response.delay = 0.5 }
            return response
        }
        let order = Locked<[String]>([])
        let clock = ContinuousClock()
        let began = clock.now
        async let slow: Void = {
            _ = try await server.session.data(from: gateway.appending(path: "slow"))
            order.withLock { $0.append("slow") }
        }()
        try await Task.sleep(for: .milliseconds(50))
        _ = try await server.session.data(from: gateway.appending(path: "fast"))
        order.withLock { $0.append("fast") }
        try await slow
        #expect(order.value == ["fast", "slow"])
        #expect(clock.now - began >= .milliseconds(450))
    }

    @Test("The demo LAPS settings carry the automatic rotation, as a tenant answers them")
    func demoLAPSSettings() throws {
        let server = DemoJamfProServer()
        let host = URL(string: "https://contoso.demo.invalid")!
        let signIn = server.respond(to: DemoRequest(method: "POST", url: host.appending(path: "api/oauth/token"),
                                                     body: Data("grant_type=client_credentials&client_id=c&client_secret=s".utf8)))
        let token = try #require(try LosslessJSON(data: signIn.body)["access_token"]?.text)
        let answer = server.respond(to: DemoRequest(method: "GET", url: host.appending(path: "api/v2/local-admin-password/settings"),
                                                     headers: ["Authorization": "Bearer \(token)"]))
        let json = try LosslessJSON(data: answer.body)
        #expect(answer.status == 200)
        #expect(json["autoRotateEnabled"]?.bool == true && json["autoRotateExpirationTime"]?.text == "7776000")
        #expect(json["passwordRotationTime"]?.text == "3600" && json["autoDeployEnabled"]?.bool == true)
    }

    @Test("The demo passcode component is in Jamf’s documented shape: a version, each setting with Included and Value")
    func demoPasscodeShape() throws {
        let components = DemoSamples.platformBlueprints().flatMap { blueprint in
            (blueprint["steps"]?.arrayValue ?? []).flatMap { $0["components"]?.arrayValue ?? [] }
        }
        let passcode = try #require(components.first { $0["identifier"]?.text == "com.jamf.ddm.passcode-settings" })
        let configuration = try #require(passcode["configuration"])
        #expect(configuration["version"]?.text == "2")
        #expect(configuration["MinimumLength"]?["Included"]?.bool == true && configuration["MinimumLength"]?["Value"]?.text == "6")
        #expect(configuration["RequireAlphanumericPasscode"]?["Value"]?.bool == false)
        #expect(configuration["minimumLength"] == nil, "not the old flat shape")
    }
}
