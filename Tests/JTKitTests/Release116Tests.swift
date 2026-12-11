import Foundation
import SwiftUI
import Testing
@testable import JTKit
import JTKitTestSupport

/// 1.16.0: a second demo Jamf Platform organization with a "can't be
/// reached" switch, "All" on the active role, a plain sign-in failure, and
/// every privilege of a command.
@Suite("1.16.0: several connections")
@MainActor
struct Release116Tests {
    @MainActor
    private struct Demo {
        let mode: DemoMode

        func client(_ connection: Connection, log: ActivityLog? = nil) throws -> JamfPlatform.Client {
            let source = try #require(mode.source(for: connection))
            return try JamfPlatform.Client(connection: source.connection, secret: source.secret,
                                           recorder: RequestRecorder(session: source.session, log: log), sleep: { _ in })
        }

        func catalog() async throws -> AppleReleases.Catalog {
            let source = mode.jamfPlatform()
            return try await AppleReleases.Client(recorder: RequestRecorder(session: source.session, log: nil), userAgent: "JTKit tests",
                                                  sofaURL: DemoAppleReleaseServer.sofaURL,
                                                  gdmfURL: DemoAppleReleaseServer.gdmfURL).catalog()
        }
    }

    private func demo(installEurope: Bool = true, now: Date = Date()) -> Demo {
        let defaults = UserDefaults(suiteName: "jtkit-116-\(UUID().uuidString)")!
        let mode = DemoMode(key: "demoMode", defaults: defaults, arguments: ["app"])
        DemoSoftwareUpdate.install(on: mode.jamfPlatformServer, now: now)
        if installEurope { DemoSoftwareUpdate.Organization.contosoEurope.install(on: mode.jamfPlatformEuropeServer, now: now) }
        return Demo(mode: mode)
    }

    // MARK: The second organization

    @Test("Contoso Europe: its own name, ID, environment and demo-network host, and a demo connection")
    func europeConnection() throws {
        let europe = Connection.demoJamfPlatformEurope
        let contoso = Connection.demoJamfPlatform
        #expect(europe.name == "Contoso Europe (Demo)")
        #expect(europe.isDemo && europe.service == .jamfPlatform)
        #expect(europe.id != contoso.id && europe.environmentID != contoso.environmentID && europe.clientID != contoso.clientID)
        #expect(europe.hostOverride == "contoso-europe-platform.demo.invalid" && europe.hostOverride != contoso.hostOverride)
        #expect(DemoSamples.isDemoID(europe.id.uuidString) && DemoSamples.isDemoID(europe.environmentID))
        #expect(Connection.demoConnections.contains(europe))
    }

    @Test("Demo Mode serves it from its own server; Contoso’s source is unchanged")
    func europeSource() async throws {
        let demo = demo()
        let source = try #require(demo.mode.source(for: .demoJamfPlatformEurope))
        #expect(source.connection == .demoJamfPlatformEurope)
        #expect(demo.mode.jamfPlatformEurope().connection == .demoJamfPlatformEurope)
        #expect(demo.mode.jamfPlatform().connection == .demoJamfPlatform)
        #expect(demo.mode.jamfPlatformEuropeServer !== demo.mode.jamfPlatformServer)

        let europe = try await demo.client(.demoJamfPlatformEurope).environments()
        #expect(europe.map(\.name) == ["Contoso Europe"] && europe.map(\.id) == [DemoSamples.europePlatformEnvironmentID])
        let contoso = try await demo.client(.demoJamfPlatform).environments()
        #expect(contoso.map(\.name) == ["Contoso"] && contoso.map(\.id) == [DemoSamples.platformEnvironmentID])
    }

    @Test("Opt-in: Contoso’s server knows nothing of Europe, and Europe’s holds nothing until an app installs samples")
    func optIn() async throws {
        let bare = demo(installEurope: false)
        #expect(try await JamfPlatform.Blueprints(client: bare.client(.demoJamfPlatformEurope)).list().isEmpty)
        let groups = try await bare.client(.demoJamfPlatformEurope).deviceGroups()
        #expect(groups.map(\.name) == ["All Managed Macs", "All Managed iPads"])

        let full = demo()
        let contoso = try await JamfPlatform.Blueprints(client: full.client(.demoJamfPlatform)).list().map(\.name)
        #expect(!contoso.contains { $0.hasPrefix("Contoso Europe") })
        #expect(contoso.filter { $0 == "Contoso – Mac Update" }.count == 1)
    }

    @Test("Europe’s samples: another iPad target, fewer devices, a Blueprint name shared with Contoso’s")
    func europeSamples() async throws {
        let demo = demo()
        let europe = DemoSoftwareUpdate.Organization.contosoEurope
        let contoso = DemoSoftwareUpdate.Organization.contoso
        let names = try await JamfPlatform.Blueprints(client: demo.client(.demoJamfPlatformEurope)).list().map(\.name)
        #expect(Set(names) == ["Contoso Europe – iPad Update", "Contoso – Mac Update", "Contoso Europe – Content Caches"])
        #expect(europe.macBlueprintName == contoso.macBlueprintName && europe.macBlueprintID != contoso.macBlueprintID)
        #expect(europe.iPadTargetVersion == "27.0.2" && europe.iPadTargetVersion != contoso.iPadTargetVersion)
        #expect(europe.devices.count < contoso.devices.count)
        // no serial, ID or number shared with Contoso’s devices
        let mine = europe.devices + europe.formerDevices, theirs = contoso.devices + contoso.formerDevices
        #expect(Set(mine.map(\.serial)).isDisjoint(with: theirs.map(\.serial)))
        #expect(Set(mine.map(\.managementID)).isDisjoint(with: theirs.map(\.managementID)))
        #expect(Set(mine.map(\.platformID)).isDisjoint(with: theirs.map(\.platformID)))
        #expect(mine.allSatisfy { $0.serial.hasPrefix("ZZDEMOE") })
        #expect(contoso.devices.allSatisfy { $0.serial.hasPrefix("ZZDEMOU") })
    }

    @Test("Europe reads end to end: its iPads against 27.0.2, its Macs against the shared Blueprint, with Blueprint health")
    func europeReading() async throws {
        let demo = demo()
        let europe = DemoSoftwareUpdate.Organization.contosoEurope
        let reader = SoftwareUpdateRules.Reader(client: try demo.client(.demoJamfPlatformEurope), catalog: try await demo.catalog(),
                                                serverTimeZone: .gmt)
        let iPads = try await reader.read(blueprintID: europe.iPadBlueprintID)
        #expect(iPads.scope.map(\.name) == ["Shop iPads"])
        #expect(Set(iPads.devices.map(\.name)) == Set(europe.iPads.map(\.name)))
        #expect(iPads.devices.first { $0.name == "Shop iPad 01" }?.category == .onTarget)
        #expect(iPads.devices.first { $0.name == "Shop iPad 02" }?.category == .inProgress)
        #expect(iPads.devices.first { $0.name == "Shop iPad 03" }?.category == .failed)
        #expect(iPads.devices.allSatisfy { $0.targetVersion == "27.0.2" })
        #expect(iPads.health != nil)

        let macs = try await reader.read(blueprintID: europe.macBlueprintID)
        #expect(macs.blueprint.overview.name == "Contoso – Mac Update")
        #expect(macs.scope.map(\.name) == ["Office Macs"])
        #expect(Set(macs.devices.map(\.name)) == Set(europe.macs.map(\.name)))
        #expect(macs.devices.first { $0.name == "Office Mac 01" }?.category == .onTarget)
        #expect(macs.devices.first { $0.name == "Office Mac 04" }?.category == .offline)
        #expect(macs.ruleText(blocks: macs.blocks) == "Minor updates, 14 days after their release")
    }

    @Test("Europe’s content caches: one OK, an offline Mac configured without a cache, one without a caching Blueprint")
    func europeCaches() async throws {
        let demo = demo()
        let result = try await ContentCacheRules.Sweep(client: try demo.client(.demoJamfPlatformEurope)).read()
        #expect(result.problems.isEmpty)
        #expect(Set(result.caches.map(\.id)) == ["401", "403"])
        let ok = try #require(result.caches.first { $0.id == "401" })
        #expect(ok.health.level == .ok && ok.siteName == "Lyon Office" && !ok.isUnplanned)
        #expect(try #require(result.caches.first { $0.id == "403" }).isUnplanned)
        let blueprint = try #require(result.cachingBlueprints.first)
        #expect(result.cachingBlueprints.count == 1 && blueprint.name == "Contoso Europe – Content Caches")
        #expect(blueprint.configured.map(\.id) == ["401", "404"])
        let offline = try #require(blueprint.configured.first { $0.id == "404" })
        #expect(!offline.isActivated && offline.declaration != .applied, "Office Mac 04 is offline")

        let now = Date()
        let sweeps = DemoContentCaching.pastSweeps(of: .contosoEurope, now: now)
        #expect(Set(sweeps.map(\.cacheID)) == ["401", "403"] && sweeps.count == 20)
        #expect(DemoContentCaching.pastSweeps(now: now) == DemoContentCaching.pastSweeps(of: .contoso, now: now))
    }

    @Test("Europe’s history: five refreshes per Blueprint, without pilot devices")
    func europeHistory() {
        let past = DemoSoftwareUpdate.Organization.contosoEurope.pastRefreshes()
        #expect(past.count == 10)
        #expect(past.allSatisfy { $0.extraScopeGroup == nil && $0.formerMembers.isEmpty })
        let now = Date()
        #expect(DemoSoftwareUpdate.pastRefreshes(now: now) == DemoSoftwareUpdate.Organization.contoso.pastRefreshes(now: now))
    }

    // MARK: Can't be reached

    @Test("The switch: while on, every request fails at once without retries; off again, it answers; Contoso carries on")
    func unreachable() async throws {
        let demo = demo()
        let server = demo.mode.jamfPlatformEuropeServer
        #expect(!server.isUnreachable)
        let log = ActivityLog()
        let europe = try demo.client(.demoJamfPlatformEurope, log: log)

        server.isUnreachable = true
        await #expect {
            _ = try await europe.environments()
        } throws: { error in
            guard case let .transport(_, _, code, _)? = (error as? JamfPlatform.APIError)?.kind else { return false }
            return code == .cannotFindHost
        }
        #expect(server.requestCount == 0, "nothing was answered")
        #expect(try await demo.client(.demoJamfPlatform).environments().map(\.name) == ["Contoso"])

        server.isUnreachable = false
        #expect(try await europe.environments().map(\.name) == ["Contoso Europe"])
    }

    @Test("A demo answer can be no answer at all")
    func unreachableResponse() {
        #expect(DemoResponse.unreachable.failure == .cannotFindHost)
        #expect(DemoResponse(status: 200).failure == nil)
    }

    // MARK: "All" on the active role

    @Test("ConnectionRole.active offers “All” when given one, and keeps its VoiceOver name")
    func activeWithAll() {
        var chosen: UUID?
        let selection = Binding<UUID?>(get: { chosen }, set: { chosen = $0 })
        let all = AllConnectionsChoice(title: "All Connections")
        let role = ConnectionRole.active(selection: selection, all: all)
        #expect(role.all === all && role.title == "Active connection" && role.useTitle == "Use This Connection")
        #expect(role.accessibilityName == ConnectionMenuText.menuTitle)
        all.isChosen = true
        #expect(role.usesAll(connectionCount: 2) && !role.usesAll(connectionCount: 1))
        #expect(ConnectionRole.active(selection: selection).all == nil)
        // the role built by hand, as apps did before, is named after its title
        #expect(ConnectionRole("Active connection", selection: selection, all: all).accessibilityName == "Active connection")
    }

    // MARK: The sign-in failure

    private func refusedSignIn(_ status: Int = 401, server: JamfPlatform.Server = .platformAPI,
                               signIn: SignInMethod = .apiClient) -> JamfPlatform.APIError {
        let body = Data(#"{"error":"unauthorized_client","error_description":"Invalid client or Invalid client credentials"}"#.utf8)
        var error = JamfPlatform.APIError(HTTPError.status(HTTPResponse(status: status, headers: ["Content-Type": "application/json"],
                                                                        data: body),
                                                           method: "POST", path: "auth/token", duringSignIn: true))
        error.server = server
        error.signIn = signIn
        return error
    }

    @Test("A refused sign-in reads as one plain sentence, with the hint")
    func plainSignIn() {
        let error = refusedSignIn()
        let lines = error.message().components(separatedBy: "\n")
        #expect(lines.first == "Sign-in failed: the client ID or secret isn’t accepted.")
        #expect(lines.dropFirst().allSatisfy { error.standardHints.contains($0) })
        #expect(!error.message().contains("HTTP 401") && !error.message().contains("unauthorized_client"))
        #expect(error.localizedDescription == error.message())
        #expect(error.plainSignInFailure == JamfPlatform.APIError.signInFailedAPIClient)
        #expect(refusedSignIn(400).message().hasPrefix(JamfPlatform.APIError.signInFailedAPIClient), "unauthorized_client")
        // a 400 that isn't about the credentials keeps the server's words
        var badRequest = refusedSignIn(400)
        badRequest.kind = .signIn(status: 400, body: JamfPlatform.ErrorBody(errors: [.init(code: "invalid_scope")]), text: nil)
        #expect(badRequest.plainSignInFailure == nil)
        #expect(badRequest.message().hasPrefix("Sign-in failed: HTTP 400"))
        // the app's own hint comes once, after the sentence
        #expect(error.message(appHints: ["Check Settings › Connections."]).components(separatedBy: "\n")
            == [JamfPlatform.APIError.signInFailedAPIClient, "Check Settings › Connections."] + error.standardHints)
    }

    @Test("The technical detail stays: technicalMessage, the bug report and the activity log")
    func technicalDetail() async throws {
        let error = refusedSignIn()
        let technical = error.technicalMessage()
        #expect(technical.hasPrefix("Sign-in failed: HTTP 401 Unauthorized\nunauthorized_client: Invalid client or Invalid client credentials"))
        #expect(error.report.contains("HTTP 401 Unauthorized") && error.report.contains("unauthorized_client"))

        // the activity log keeps the server's answer of the refused sign-in
        let log = ActivityLog()
        let server = MockServer { request in
            request.url.path().hasSuffix("auth/token")
                ? .json(401, #"{"error":"unauthorized_client","error_description":"Invalid client or Invalid client credentials"}"#)
                : .json(200, "{}")
        }
        let connection = Connection(name: "Test", service: .jamfPlatform, region: .us, environmentID: UUID().uuidString.lowercased(),
                                    hostOverride: "platform.example.invalid", clientID: "client")
        let client = try JamfPlatform.Client(connection: connection, secret: { "wrong" },
                                             recorder: RequestRecorder(session: server.session, log: log), sleep: { _ in })
        await #expect {
            _ = try await client.environments()
        } throws: { thrown in
            (thrown as? JamfPlatform.APIError)?.message().hasPrefix(JamfPlatform.APIError.signInFailedAPIClient) == true
        }
        let note = try #require(log.entries.first { $0.category == "Sign-in" && $0.isWarning }?.note)
        #expect(note.hasPrefix("Sign-in failed: HTTP 401 Unauthorized\n"))
        #expect(note.contains("unauthorized_client") && note.contains("Invalid client or Invalid client credentials"))
        #expect(!note.contains("wrong"), "never the secret")
        #expect(!note.contains("Check the client ID"), "the error's own lines, without the hints")
        #expect(log.entries.filter { $0.category == "Sign-in" && $0.isWarning }.count == 1, "one note per refused sign-in")
    }

    @Test("A Jamf Pro user account’s sentence names the username and password; other statuses keep the status line")
    func otherSignIns() {
        #expect(refusedSignIn(server: .jamfPro, signIn: .usernamePassword).message()
            .hasPrefix("Sign-in failed: the username or password isn’t accepted."))
        #expect(refusedSignIn(server: .jamfPro, signIn: .apiClient).message().hasPrefix(JamfPlatform.APIError.signInFailedAPIClient))
        let serverError = refusedSignIn(500)
        #expect(serverError.plainSignInFailure == nil)
        #expect(serverError.message().hasPrefix("Sign-in failed: HTTP 500"))
        #expect(serverError.message() == serverError.technicalMessage())
        // every other error reads the same both ways
        let forbidden = JamfPlatform.APIError(.status(403, body: nil, text: nil, method: "GET", path: "x"))
        #expect(forbidden.message() == forbidden.technicalMessage())
    }

    // MARK: Every privilege of a command

    @Test("privileges(for:): the command’s own first, and the second where Jamf Pro needs two")
    func privileges() {
        #expect(MDMCommand.redeployFramework.privileges(for: .computer) == [.sendComputerInstallPackageCommand, .readComputerCheckIn])
        #expect(MDMCommand.lockComputer.privileges(for: .computer) == [.sendComputerRemoteLockCommand, .viewMDMCommandInformation])
        #expect(MDMCommand.clearPasscode.privileges(for: .mobileDevice)
            == [.sendMobileDeviceRemovePasscodeCommand, .viewMDMCommandInformation, .readMobileDevices])
        #expect(MDMCommand.blankPush.privileges(for: .computer) == [.viewMDMCommandInformation, .sendDeclarativeManagementCommand])
        #expect(MDMCommand.wipeComputer.privileges(for: .computer) == [.sendComputerRemoteWipeCommand])
        for command in MDMCommand.allCases {
            for kind in [MDMCommand.DeviceKind.computer, .mobileDevice] {
                let all = command.privileges(for: kind)
                #expect(all.first == command.privilege(for: kind), "\(command)")
                #expect(Set(all).count == all.count, "\(command): no privilege twice")
            }
        }
        #expect(JamfPlatform.Client.localAdminRotationTimePrivileges == [.readUserInitiatedEnrollment, .updateLocalAdminPasswordSettings])
    }
}
