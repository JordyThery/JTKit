import Foundation
import Testing
@testable import JTKit
@testable import JTKitContentCaching
import JTKitTestSupport

// Review of 23 December 2026 (2.1.0). Made-up serials and hosts; no real network.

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
private let iPad2 = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD002", id: "8", kind: .mobileDevice, managementID: "MGMT-8")

private func message(_ outcome: MDMCommand.Outcome) -> String {
    if case let .failed(text) = outcome { return text }
    return "\(outcome)"
}

/// The text of an unconfirmed command (2.3.0: the outcome is `.unconfirmed`,
/// its line in `DeviceOutcome.detail`); a failure’s own text otherwise.
private func line(_ item: MDMCommand.DeviceOutcome) -> String {
    item.outcome == .unconfirmed ? item.detail ?? "" : message(item.outcome)
}

@MainActor
@Suite("2.1.0: a command that reached the server and got no clear answer may have been sent")
struct UnconfirmedWriteTests {
    @Test func jamfProWipeTimesOut() async throws {
        let server = MockServer { request in
            if request.method == "POST" { throw URLError(.timedOut) }
            return .json(404, "{}")
        }
        let client = try jamfPro(server)
        let result = try await client.send(.wipeMobile, to: [iPad],
                                           approval: try approve(.wipeMobile, [iPad], on: .jamfPro,
                                                                 destination: client.commandDestination))
        #expect(result.outcomes[0].outcome == .unconfirmed)
        let text = line(result.outcomes[0])
        #expect(text.hasPrefix("Jamf Pro didn’t confirm the command ("))
        #expect(text.contains("It may have been sent"))
    }

    @Test func jamfProBatchAnswers504() async throws {
        let server = MockServer { _ in .json(504, "{}") }
        let client = try jamfPro(server)
        let result = try await client.send(.restartMobile, to: [iPad, iPad2], approval: nil)
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed, .unconfirmed])
        #expect(result.outcomes.map(\.detail)
                == Array(repeating: MDMCommand.unconfirmedMessage(on: .jamfPro, detail: "HTTP 504"), count: 2))
        #expect(line(result.outcomes[0])
                == "Jamf Pro didn’t confirm the command (HTTP 504). It may have been sent: check the device in Jamf Pro before sending it again.")
    }

    @Test func jamfProRefusalOrUnreachableServerStaysFailed() async throws {
        let refused = MockServer { _ in .json(400, #"{"httpStatus":400,"errors":[]}"#) }
        let first = try await jamfPro(refused).send(.restartMobile, to: [iPad], approval: nil)
        #expect(!message(first.outcomes[0].outcome).contains("may have been sent"))

        let unreachable = MockServer { _ in throw URLError(.cannotConnectToHost) }
        let second = try await jamfPro(unreachable).send(.restartMobile, to: [iPad], approval: nil)
        #expect(!message(second.outcomes[0].outcome).contains("may have been sent"))
    }

    @Test func aReadThatTimesOutBeforeTheWriteIsNotUnconfirmed() async throws {
        // Clear Passcode reads the unlock token first; no write was started
        let server = MockServer { _ in throw URLError(.timedOut) }
        let client = try jamfPro(server)
        let result = try await client.send(.clearPasscode, to: [iPad],
                                           approval: try MDMCommand.clearPasscode.needsApproval(on: .jamfPro)
                                            ? approve(.clearPasscode, [iPad], on: .jamfPro, destination: client.commandDestination) : nil)
        #expect(!message(result.outcomes[0].outcome).contains("may have been sent"))
    }

    @Test func jamfSchoolWipeAnswers502() async throws {
        let server = MockServer { _ in .json(502, "{}") }
        let client = try school(server)
        let device = MDMCommand.Target.jamfSchool(serial: "ZZTESTIPD002", udid: "00008103-001A2C3E0C38001E", kind: .mobileDevice)
        let result = try await client.send(.wipeMobile, to: [device],
                                           approval: try approve(.wipeMobile, [device], on: .jamfSchool,
                                                                 destination: client.commandDestination))
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed])
        #expect(result.outcomes.map(\.detail) == [MDMCommand.unconfirmedMessage(on: .jamfSchool, detail: "HTTP 502")])
    }

    @Test func intuneWipeConnectionLost() async throws {
        let server = MockServer { _ in throw URLError(.networkConnectionLost) }
        let client = intune(server)
        let devices = [MDMCommand.Target.intune(serial: "ZZTESTPAD001", managedDeviceID: "i-1", kind: .mobileDevice)]
        let result = try await client.send(.wipeMobile, to: devices,
                                           approval: try approve(.wipeMobile, devices, on: .intune,
                                                                 destination: client.commandDestination))
        #expect(result.outcomes[0].outcome == .unconfirmed)
        let text = line(result.outcomes[0])
        #expect(text.hasPrefix("Intune didn’t confirm the command ("))
        #expect(text.hasSuffix("check the device in Intune before sending it again."))
    }

    @Test func appleBusinessSharesTheRule() {
        #expect(ABM.notReachedCodes == RequestDispatch.notReachedCodes)
        #expect(RequestDispatch.unconfirmedDetail(of: URLError(.cannotFindHost)) == nil)
        #expect(RequestDispatch.unconfirmedDetail(of: URLError(.timedOut)) != nil)
    }
}

@Suite("2.1.0: serials in a filter are found whatever their shape")
struct FilterSerialTests {
    private func devices(_ path: String) -> [String] {
        IdentifierMasker.identifiers(inPath: path).filter { $0.kind == .device }.map(\.value)
    }

    @Test func letterSerialAfterADottedKey() {
        #expect(devices(#"/api/v2/computers-inventory?filter=hardware.serialNumber=="QWERTYUIOP""#) == ["QWERTYUIOP"])
    }

    @Test func everyValueOfAList() {
        #expect(devices(#"/api/v2/mobile-devices?filter=serialNumber=in=("QWERTYUIOP","ASDFGHJKLZ","C02ABC12DEFG")"#)
                == ["QWERTYUIOP", "ASDFGHJKLZ", "C02ABC12DEFG"])
        #expect(devices("/v1/orgDevices?filter[serialNumber]=QWERTYUIOP,ASDFGHJKLZ") == ["QWERTYUIOP", "ASDFGHJKLZ"])
    }

    @Test func aSerialTypedInLowercase() {
        #expect(devices(#"/api/v2/computers-inventory?filter=hardware.serialNumber=="c02abc12defg""#) == ["c02abc12defg"])
    }

    @Test func otherFilterValuesStayVisible() {
        #expect(devices(#"/api/v2/computers-inventory?filter=general.name=="Conference"&section=HARDWARE"#).isEmpty)
        #expect(devices(#"/api/v2/computers-inventory?filter=hardware.serialNumber=="QWERTYUIOP"&section=GENERALSECTION"#)
                == ["QWERTYUIOP"])
    }
}

@Suite("2.1.0: an address with a username and password in it isn’t used")
struct UserInAddressTests {
    @Test func refusedForJamfProAndJamfSchool() {
        let address = "https://admin:s3cretPassw0rd@jamf.example.com"
        #expect(Connection.addressProblem(address) == Connection.userInAddressProblem)
        #expect(Connection.addressProblem("admin@jamf.example.com") == Connection.userInAddressProblem)
        #expect(!Connection.isWebAddress(address))
        #expect(Connection.serverOrigin(address) == nil)
        #expect(JamfSchool.baseURL("admin:s3cretPassw0rd@school.jamf.example") == nil)
        #expect(Connection.addressProblem("https://jamf.example.com") == nil)
    }

    @Test func theLogNeverShowsThem() throws {
        let url = try #require(URL(string: "https://admin:s3cretPassw0rd@jamf.example.com/api/v1/ping?x=1"))
        let text = Redaction.url(url)
        #expect(!text.contains("s3cretPassw0rd"))
        #expect(!text.contains("admin"))
        #expect(text.hasPrefix("https://jamf.example.com/api/v1/ping"))
    }
}

@Suite("2.1.0: the redaction backstop knows more key names and shapes")
struct RedactionBackstopTests {
    @Test(arguments: ["apikey", "APIKEY", "x-apikey", "pwd", "psk", "privatekey", "recoverykey", "pincode",
                      "macOsUnlockCode", "X-Amz-Signature", "accesskey"])
    func secretKeyNames(_ key: String) {
        #expect(Redaction.isSecretKey(key))
    }

    @Test(arguments: ["keyID", "publicKey", "keyboard", "shipping", "monkey", "tokenType", "name", "serialNumber", "signatureVersion"])
    func ordinaryKeyNames(_ key: String) {
        #expect(!Redaction.isSecretKey(key))
    }

    @Test func jsonEscapedInsideAString() {
        let text = #"{"error":{"message":"{\"client_secret\":\"Zx9-secretvalue-123\",\"code\":\"InvalidAuth\"}"}}"#
        let redacted = Redaction.text(text)
        #expect(!redacted.contains("Zx9-secretvalue-123"))
        #expect(redacted.contains("InvalidAuth"))
    }

    @Test func xmlCDATAValue() {
        let redacted = Redaction.text("<account><name>lab</name><password><![CDATA[Hunter2-long-value]]></password></account>")
        #expect(!redacted.contains("Hunter2-long-value"))
        #expect(redacted.contains("<name>lab</name>"))
    }

    @Test func signedQuery() throws {
        let url = try #require(URL(string: "https://bucket.example/file.pkg?X-Amz-Credential=a&X-Amz-Signature=abcdef0123456789"))
        #expect(!Redaction.url(url).contains("abcdef0123456789"))
    }
}

@Suite("2.1.0: a deadline in the hour skipped when summer time starts still has a moment")
struct SkippedHourDeadlineTests {
    @Test func europeAndChile() throws {
        let brussels = try #require(TimeZone(identifier: "Europe/Brussels"))
        let date = try #require(JamfPlatform.SoftwareUpdateBlock.deadline("2026-03-29T02:30:00", in: brussels))
        #expect(date == Date(timeIntervalSince1970: 1_774_747_800))   // 03:30 CEST
        let santiago = try #require(TimeZone(identifier: "America/Santiago"))
        #expect(JamfPlatform.SoftwareUpdateBlock.deadline("2026-09-06T00:00", in: santiago) != nil)
    }
}

@Suite("2.1.0: the rate limit’s wait is never longer than its window")
struct RateLimitClockTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_800_000_000)
        private var slept = [Duration]()
        var now: Date { lock.withLock { value } }
        var sleeps: [Duration] { lock.withLock { slept } }
        func set(_ date: Date) { lock.withLock { value = date } }
        func sleep(_ duration: Duration) {
            lock.withLock {
                slept.append(duration)
                value += Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
            }
        }
    }

    @Test func clockSetBackAnHour() async throws {
        let server = MockServer { _ in .json(200, "{}") }
        let clock = Clock()
        let http = HTTPClient(baseURL: URL(string: "https://api.example.com")!, tokens: nil,
                              recorder: RequestRecorder(session: server.session, log: nil),
                              rateLimit: RateLimit(requests: 2, per: 60, explanation: "Two a minute"),
                              sleep: { clock.sleep($0) }, now: { clock.now })
        _ = try await http.send(HTTPRequest(path: "a"))
        _ = try await http.send(HTTPRequest(path: "a"))
        clock.set(clock.now - 3600)
        _ = try await http.send(HTTPRequest(path: "a"))
        #expect(server.requests.count == 3)
        let longest = clock.sleeps.max() ?? .zero
        #expect(longest <= .seconds(61))
    }
}

@MainActor
@Suite("2.1.0: one approval can’t be used through both of Intune’s doors")
struct IntuneApprovalDoorsTests {
    private let devices = [MDMCommand.Target.intune(serial: "ZZTESTPAD001", managedDeviceID: "i-1", kind: .mobileDevice)]

    @Test func wholeThenPerDevice() async throws {
        let server = MockServer { _ in MockResponse(status: 204, body: Data()) }
        let client = intune(server)
        let approval = try approve(.wipeMobile, devices, on: .intune, destination: client.commandDestination)
        _ = try await client.send(.wipeMobile, to: devices, approval: approval)
        await #expect(throws: MDMCommand.Refusal.self) {
            try await client.perform(.wipeMobile, intuneDeviceID: "i-1", approval: approval)
        }
        #expect(server.requests.count == 1)
    }

    @Test func perDeviceThenWhole() async throws {
        let server = MockServer { _ in MockResponse(status: 204, body: Data()) }
        let client = intune(server)
        let approval = try approve(.wipeMobile, devices, on: .intune, destination: client.commandDestination)
        try await client.perform(.wipeMobile, intuneDeviceID: "i-1", approval: approval)
        await #expect(throws: MDMCommand.Refusal.self) {
            _ = try await client.send(.wipeMobile, to: devices, approval: approval)
        }
        #expect(server.requests.count == 1)
    }
}

@MainActor
@Suite("2.1.0: a late 401 doesn’t throw away a token another request just renewed")
struct RejectedTokenTests {
    @Test func providerKeepsANewerToken() async throws {
        let count = Locked(0)
        let server = MockServer { _ in
            let n = count.withLock { $0 += 1; return $0 }
            return .json(200, #"{"access_token":"tok-\#(n)","expires_in":1200,"token_type":"Bearer"}"#)
        }
        let tokens = try JamfPlatform.TokenProvider(connection: Connection(name: "Sandbox", service: .jamfPlatform, clientID: "client-1"),
                                                    secret: { "s3cr3t" },
                                                    recorder: RequestRecorder(session: server.session, log: nil))
        #expect(try await tokens.token() == "tok-1")
        await tokens.forgetToken(rejected: "tok-0")
        #expect(try await tokens.token() == "tok-1")
        await tokens.forgetToken(rejected: "tok-1")
        #expect(try await tokens.token() == "tok-2")
        #expect(server.requests.count == 2)
    }

    final class Source: BearerTokenSource, @unchecked Sendable {
        let rejected = Locked([String]())
        func token() async throws -> String { "tok-A" }
        func forgetToken() async { rejected.withLock { $0.append("*") } }
        func forgetToken(rejected token: String) async { rejected.withLock { $0.append(token) } }
    }

    @Test func theClientNamesTheTokenItSent() async throws {
        let calls = Locked(0)
        let server = MockServer { _ in calls.withLock { $0 += 1; return $0 } == 1 ? .json(401, "{}") : .json(200, "{}") }
        let source = Source()
        let http = HTTPClient(baseURL: URL(string: "https://api.example.com")!, tokens: source,
                              recorder: RequestRecorder(session: server.session, log: nil), sleep: { _ in })
        _ = try await http.send(HTTPRequest(path: "a"))
        #expect(source.rejected.value == ["tok-A"])
    }
}

@Suite("2.1.0: a number outside Int’s range is nil, never a crash")
struct HugeNumberTests {
    @Test func losslessInt() throws {
        let json = try LosslessJSON(data: Data(#"{"a":1e30,"b":1e400,"c":42,"d":12.9}"#.utf8))
        #expect(json["a"]?.int == nil)
        #expect(json["b"]?.int == nil)
        #expect(json["c"]?.int == 42)
        #expect(json["d"]?.int == 12)
    }

    @Test func contentCacheValues() {
        for value in ["nan", "inf", "18446744073709551616", "1e30"] {
            let status = JamfPro.ContentCacheStatus(items: [
                JamfPro.StatusItem(key: "content-cache.info.cache-used", value: value, lastUpdateTime: "2026-11-25T09:13:50.91"),
                JamfPro.StatusItem(key: "content-cache.info.cache-status", value: "OK", lastUpdateTime: "2026-11-25T09:13:50.91"),
            ])
            #expect(status?.info?.cacheUsed == nil)
            #expect(JamfPro.ContentCacheStatus.percent(value) == nil)
        }
        #expect(JamfPro.ContentCacheStatus.percent("0.15") == 15)
    }
}

@MainActor
@Suite("2.1.0: two records with one serial on one connection are both known")
struct TwoRecordsOneSerialTests {
    @Test func jamfProBatchKeepsTheOthers() async throws {
        let server = MockServer { request in
            guard request.method == "GET" else { return .json(404, "{}") }
            return .json(200, #"""
            {"totalCount":3,"results":[
              {"id":"11","udid":"A","hardware":{"serialNumber":"ZZTESTMAC001"}},
              {"id":"12","udid":"B","hardware":{"serialNumber":"ZZTESTMAC001"}},
              {"id":"13","udid":"C","hardware":{"serialNumber":"ZZTESTMAC002"}}]}
            """#)
        }
        let batch = try await jamfPro(server).computers(serials: ["ZZTESTMAC001", "ZZTESTMAC002"], sections: [.hardware])
        #expect(batch.records["ZZTESTMAC001"]?.id == "11")
        #expect(batch.otherRecords["ZZTESTMAC001"]?.map(\.id) == ["12"])
        #expect(batch.otherRecords["ZZTESTMAC002"] == nil)
        #expect(batch.recordCount(serial: "zztestmac001") == 2)
        #expect(batch.recordCount(serial: "ZZTESTMAC002") == 1)
    }

    @Test func intunePrefersTheRecordThatSyncedLast() {
        let old = Graph.ManagedDevice(id: "old", serialNumber: "ZZTESTPAD001")
        var oldRecord = old
        oldRecord.lastSyncDateTime = "2026-11-20T08:00:00Z"
        var newRecord = Graph.ManagedDevice(id: "new", serialNumber: "zztestpad001")
        newRecord.lastSyncDateTime = "2026-12-22T08:00:00Z"
        var never = Graph.ManagedDevice(id: "never", serialNumber: "ZZTESTPAD001")
        never.lastSyncDateTime = "0001-01-01T00:00:00Z"
        let grouped = Graph.Client.newestBySerial([oldRecord, never, newRecord])
        #expect(grouped["ZZTESTPAD001"]?.map(\.id) == ["new", "old", "never"])
    }
}

@Suite("2.1.0: a beta build of the target’s own version isn’t on target")
struct SeedBuildOfTargetTests {
    private typealias S = Sample

    @Test func seedOfTheTargetVersion() {
        var ctx = S.context(target: "27.0.1")
        ctx.targetBuild = "24A350"
        let status = S.status([("device.operating-system.version", "27.0.1"), ("device.operating-system.build-version", "24A5340c")])
        let device = S.classify(S.iPad(os: "27.0.1"), status, context: ctx)
        #expect(device.category != .onTarget)
        #expect(device.category.isMeasured)
        #expect(device.diagnosis.hasPrefix("Runs a beta of 27.0.1 (build 24A5340c); the release (build 24A350)"))
    }

    @Test func releaseBuildsAndRapidSecurityResponsesStayOnTarget() {
        var ctx = S.context(target: "27.0.1")
        ctx.targetBuild = "24A350"
        let release = S.status([("device.operating-system.version", "27.0.1"), ("device.operating-system.build-version", "24A350")])
        #expect(S.classify(S.iPad(os: "27.0.1"), release, context: ctx).category == .onTarget)
        // a device-specific release build of the same version: still on target
        let other = S.status([("device.operating-system.version", "27.0.1"), ("device.operating-system.build-version", "24A8352")])
        #expect(S.classify(S.iPad(os: "27.0.1"), other, context: ctx).category == .onTarget)
        // a beta of a newer version is ahead
        let ahead = S.status([("device.operating-system.version", "27.1"), ("device.operating-system.build-version", "24B5020d")])
        #expect(S.classify(S.iPad(os: "27.1"), ahead, context: ctx).category == .onTarget)
        // without a known build, as before
        let unknown = S.status([("device.operating-system.version", "27.0.1")])
        #expect(S.classify(S.iPad(os: "27.0.1"), unknown, context: ctx).category == .onTarget)
    }
}
