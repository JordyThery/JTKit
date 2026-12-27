import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// 2.0.0: a command canceled while its request is on its way is never "not
// sent" on any product; every confirmation is tied to its connection and used
// once; record deletes, Move to Trash and Apple writes take an approval and
// are refused under tests. Made-up serials and hosts; no real network.

private func jamfPro(_ server: MockServer, base: String = "https://lab.jamf.example") throws -> JamfPlatform.Client {
    try JamfPlatform.Client(baseURL: URL(string: base)!, scope: .organization, server: .jamfPro, signIn: .apiClient,
                            tokens: FixedToken("tok"), recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf Pro"),
                            sleep: { _ in }, random: { 0 })
}

private func school(_ server: MockServer, address: String = "school.jamf.example") throws -> JamfSchool.Client {
    try JamfSchool.Client(address: address, networkID: "999001", apiKey: "KEY",
                          recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf School"),
                          sleep: { _ in }, random: { 0 })
}

private func intune(_ server: MockServer, tenant: String? = "contoso.example") -> Graph.Client {
    Graph.Client(tokens: FixedToken("tok"), access: .application,
                 recorder: Graph.recorder(session: server.session, log: nil, connection: "Contoso"),
                 tenantID: tenant, sleep: { _ in }, random: { 0 })
}

private func approve(_ command: MDMCommand, _ targets: [MDMCommand.Target], on product: MDMCommand.Product,
                     destination: MDMCommand.Destination?) throws -> MDMCommand.Confirmation.Approval {
    let confirmation = MDMCommand.Confirmation(command, plan: command.plan(for: targets, on: product), on: product,
                                               connectionName: "Lab", destination: destination)
    return try confirmation.approve(typedCount: confirmation.typedCount.map(String.init) ?? "")
}

@MainActor
private func refusal(_ body: @MainActor () async throws -> Void) async -> String? {
    do {
        try await body()
        return nil
    } catch let refusal as MDMCommand.Refusal {
        return refusal.message
    } catch let refusal as TestRun.Refusal {
        return refusal.message
    } catch {
        return "\(error)"
    }
}

private func attemptLog() -> TestRun.AttemptLog {
    TestRun.AttemptLog(fileURL: FileManager.default.temporaryDirectory.appending(path: "jtkit-\(UUID().uuidString)/attempts.jsonl"))
}

private let iPad = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD001", id: "7", kind: .mobileDevice, managementID: "MGMT-7")
private let iPad2 = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD002", id: "8", kind: .mobileDevice, managementID: "MGMT-8")

@MainActor
@Suite("2.0.0: a command canceled on its way may have been sent")
struct CanceledInFlightTests {
    @Test func jamfProWipeCanceledInFlight() async throws {
        let server = MockServer { request in
            if request.method == "POST" { throw URLError(.cancelled) }
            return .json(404, "{}")
        }
        let client = try jamfPro(server)
        let result = try await client.send(.wipeMobile, to: [iPad, iPad2],
                                           approval: try approve(.wipeMobile, [iPad, iPad2], on: .jamfPro,
                                                                 destination: client.commandDestination))
        // the first was on its way; the second was never sent
        // (not confirmed since 2.3.0, a failure with the same text before)
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed, .skipped(.stopped)])
        #expect(result.outcomes.map(\.detail) == [MDMCommand.jamfProUnconfirmedMessage, nil])
        #expect(server.requests.filter { $0.method == "POST" }.count == 1)
    }

    @Test func jamfProBatchCanceledInFlight() async throws {
        let server = MockServer { _ in throw URLError(.cancelled) }
        let client = try jamfPro(server)
        let result = try await client.send(.restartMobile, to: [iPad, iPad2], approval: nil)
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed, .unconfirmed])
        #expect(result.outcomes.map(\.detail) == Array(repeating: MDMCommand.jamfProUnconfirmedMessage, count: 2))
    }

    @Test func aReadCanceledBeforeTheWriteIsNotSent() async throws {
        // Clear Passcode reads the unlock token first: canceled there, nothing was sent
        let server = MockServer { _ in throw URLError(.cancelled) }
        let client = try jamfPro(server)
        let result = try await client.send(.clearPasscode, to: [iPad],
                                           approval: try MDMCommand.clearPasscode.needsApproval(on: .jamfPro)
                                            ? approve(.clearPasscode, [iPad], on: .jamfPro, destination: client.commandDestination) : nil)
        #expect(result.outcomes.map(\.outcome) == [.skipped(.stopped)])
    }

    @Test func jamfSchoolCanceledInFlight() async throws {
        let server = MockServer { _ in throw URLError(.cancelled) }
        let client = try school(server)
        let device = MDMCommand.Target.jamfSchool(serial: "ZZTESTIPD002", udid: "00008103-001A2C3E0C38001E", kind: .mobileDevice)
        let result = try await client.send(.wipeMobile, to: [device],
                                           approval: try approve(.wipeMobile, [device], on: .jamfSchool,
                                                                 destination: client.commandDestination))
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed])
        #expect(result.outcomes.map(\.detail) == [MDMCommand.unconfirmedMessage(on: .jamfSchool)])
    }

    @Test func intuneCanceledInFlight() async throws {
        let server = MockServer { _ in throw URLError(.cancelled) }
        let client = intune(server)
        let devices = [MDMCommand.Target.intune(serial: "ZZTESTPAD001", managedDeviceID: "i-1", kind: .mobileDevice),
                       MDMCommand.Target.intune(serial: "ZZTESTPAD002", managedDeviceID: "i-2", kind: .mobileDevice)]
        let result = try await client.send(.wipeMobile, to: devices,
                                           approval: try approve(.wipeMobile, devices, on: .intune,
                                                                 destination: client.commandDestination))
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed, .skipped(.stopped)])
        #expect(result.outcomes.map(\.detail) == [MDMCommand.unconfirmedMessage(on: .intune), nil])
    }

    @Test func theActivityLogSaysNotConfirmedOrDidntReachTheDevice() {
        let log = ActivityLog()
        log.recordCommand("Wipe Device", outcomes: [.init(target: iPad, outcome: .failed("HTTP 500"))], service: "Jamf Pro", connection: nil)
        log.recordCommand("Wipe Device", outcomes: [.init(target: iPad, outcome: .failed("HTTP 500")),
                                                    .init(target: iPad2, outcome: .failed("HTTP 500"))],
                          service: "Jamf Pro", connection: nil)
        log.recordCommand("Wipe Device", outcomes: [.init(target: iPad, outcome: .unconfirmed),
                                                    .init(target: iPad2, outcome: .unconfirmed)],
                          service: "Apple Business", connection: nil)
        #expect(log.entries.map(\.detail) == ["Wipe Device didn’t reach the device", "Wipe Device reached none of the 2 devices",
                                              "Wipe Device not confirmed for 2 devices"])
    }
}

@MainActor
@Suite("2.0.0: every confirmation is tied to its connection and used once")
struct BoundApprovalTests {
    @Test func jamfProWipeForAnotherConnectionOrTwice() async throws {
        let server = MockServer { _ in .json(201, "{}") }
        let client = try jamfPro(server)
        let other = try jamfPro(server, base: "https://other.jamf.example")
        let forOther = try approve(.wipeMobile, [iPad], on: .jamfPro, destination: other.commandDestination)
        #expect(await refusal { _ = try await client.send(.wipeMobile, to: [iPad], approval: forOther) }
                == "The confirmation was for another organization or connection. Nothing was sent.")
        let approval = try approve(.wipeMobile, [iPad], on: .jamfPro, destination: client.commandDestination)
        _ = try await client.send(.wipeMobile, to: [iPad], approval: approval)
        #expect(await refusal { _ = try await client.send(.wipeMobile, to: [iPad], approval: approval) }
                == "This confirmation was already used. Confirm the command again to send it. Nothing was sent.")
        #expect(server.requests.count == 1)
    }

    @Test func jamfSchoolAndIntuneNameTheirConnection() async throws {
        let server = MockServer { _ in .json(200, #"{"code":200}"#) }
        let one = try school(server)
        let two = try school(server, address: "other.jamf.example")
        #expect(one.commandDestination != two.commandDestination)
        let device = MDMCommand.Target.jamfSchool(serial: "ZZTESTIPD002", udid: "00008103-001A2C3E0C38001E", kind: .mobileDevice)
        let forTwo = try approve(.unmanage, [device], on: .jamfSchool, destination: two.commandDestination)
        #expect(await refusal { _ = try await one.send(.unmanage, to: [device], approval: forTwo) }
                == "The confirmation was for another organization or connection. Nothing was sent.")
        #expect(server.requests.isEmpty)

        #expect(intune(server).commandDestination == MDMCommand.Destination("intune|contoso.example"))
        #expect(intune(server, tenant: "OTHER.example").commandDestination != intune(server).commandDestination)
        // a client that knows no tenant can’t send a command that needs a confirmation
        let unknown = intune(server, tenant: nil)
        #expect(unknown.commandDestination == nil)
        let target = MDMCommand.Target.intune(serial: "ZZTESTPAD001", managedDeviceID: "i-1", kind: .mobileDevice)
        let unbound = try approve(.wipeMobile, [target], on: .intune, destination: nil)
        #expect(await refusal { _ = try await unknown.send(.wipeMobile, to: [target], approval: unbound) }
                == "The confirmation doesn’t say which organization or connection it is for. Nothing was sent.")
    }

    @Test func aTokenProviderNamesTheTenant() throws {
        let server = MockServer { _ in .json(200, "{}") }
        let recorder = Graph.recorder(session: server.session, log: nil, connection: "Contoso")
        let tokens = try Graph.TokenProvider(tenantID: " Contoso.example ", clientID: UUID().uuidString, secret: { "s" },
                                             recorder: recorder)
        let client = Graph.Client(tokens: tokens, access: .application, recorder: recorder)
        #expect(client.commandDestination == MDMCommand.Destination("intune|contoso.example"))
    }
}

@MainActor
@Suite("2.0.0: record deletes, Move to Trash and Apple writes take an approval")
struct ConfirmedActionTests {
    @Test func jamfProDeletes() async throws {
        let server = MockServer { _ in .json(204, "") }
        let client = try jamfPro(server)
        let other = try jamfPro(server, base: "https://other.jamf.example")
        #expect(await refusal { try await client.deleteComputer(id: "7", approval: nil, underTests: .allowed) }
                == "Delete Records needs a confirmation first. Nothing was sent.")
        // a command’s approval isn’t a delete’s
        let wipe = try approve(.wipeMobile, [iPad], on: .jamfPro, destination: client.commandDestination)
        #expect(await refusal { try await client.deleteMobileDevice(id: "7", approval: wipe, underTests: .allowed) }
                == "The confirmation was for another action. Nothing was sent.")
        let forOther = try MDMCommand.ConfirmedAction.deleteJamfProRecords.answered(destination: other.commandDestination)
        #expect(await refusal { try await client.deleteComputer(id: "7", approval: forOther, underTests: .allowed) }
                == "The confirmation was for another organization or connection. Nothing was sent.")
        #expect(server.requests.isEmpty)

        // two records: each once, and no third
        let two = try MDMCommand.ConfirmedAction.deleteJamfProRecords.answered(count: 2, destination: client.commandDestination)
        try await client.deleteComputer(id: "7", approval: two, underTests: .allowed)
        #expect(await refusal { try await client.deleteComputer(id: "7", approval: two, underTests: .allowed) }?
            .hasPrefix("This confirmation was already used") == true)
        try await client.deleteMobileDevice(id: "7", approval: two, underTests: .allowed)
        #expect(await refusal { try await client.deleteMobileDevice(id: "8", approval: two, underTests: .allowed) }?
            .hasPrefix("This confirmation was already used") == true)
        #expect(server.requests.filter { $0.method == "DELETE" }.count == 2)
    }

    @Test func refusedUnderTestsBeforeAnythingIsSent() async throws {
        let server = MockServer { _ in .json(204, "") }
        let client = try jamfPro(server)
        let attempts = attemptLog()
        let approval = try MDMCommand.ConfirmedAction.deleteJamfProRecords.answered(destination: client.commandDestination)
        #expect(await refusal { try await client.deleteComputer(id: "7", approval: approval, underTests: .refused(log: attempts)) }
                == TestRun.CommandPolicy.recordRefusal)
        let schoolClient = try school(server)
        let trash = try MDMCommand.ConfirmedAction.moveToTrash.answered(destination: schoolClient.commandDestination)
        #expect(await refusal { try await schoolClient.trash(udid: "u-1", approval: trash, underTests: .refused(log: attempts)) }
                == TestRun.CommandPolicy.recordRefusal)
        #expect(server.requests.isEmpty)
        #expect(attempts.attempts().count == 2)
        // the refusal didn’t use the approval up
        try await client.deleteComputer(id: "7", approval: approval, underTests: .allowed)
    }

    @Test func jamfSchoolTrash() async throws {
        let server = MockServer { _ in .json(200, #"{"code":200}"#) }
        let client = try school(server)
        #expect(await refusal { try await client.trash(udid: "u-1", approval: nil, underTests: .allowed) }
                == "Move to Trash needs a confirmation first. Nothing was sent.")
        let delete = try MDMCommand.ConfirmedAction.deleteJamfProRecords.answered(destination: client.commandDestination)
        #expect(await refusal { try await client.trash(udid: "u-1", approval: delete, underTests: .allowed) }
                == "The confirmation was for another action. Nothing was sent.")
        #expect(server.requests.isEmpty)
        let trash = try MDMCommand.ConfirmedAction.moveToTrash.answered(destination: client.commandDestination)
        try await client.trash(udid: "u-1", approval: trash, underTests: .allowed)
        #expect(server.requests.map(\.method) == ["DELETE"])
    }

    @Test func appleWrites() async throws {
        let rig = AppleRig(Apple.server { request in
            request.method == "POST" && request.path == "/v1/orgDeviceActivities"
                ? .json(201, #"{"data":{"type":"orgDeviceActivities","id":"ACT1"}}"#) : nil
        })
        let release = try ABM.Activity(.release, serials: ["ZZTESTMAC001"])
        #expect(await refusal { _ = try await rig.client.submit(release, approval: nil) }
                == "Release from Organization needs a confirmation first. Nothing was sent.")
        let assign = try MDMCommand.ConfirmedAction.apple(.assign).answered(destination: rig.client.commandDestination)
        #expect(await refusal { _ = try await rig.client.submit(release, approval: assign) }
                == "The confirmation was for another action. Nothing was sent.")
        let two = try ABM.Activity(.release, serials: ["ZZTESTMAC001", "ZZTESTMAC002"])
        let forOne = try MDMCommand.ConfirmedAction.apple(.release).answered(count: 1, destination: rig.client.commandDestination)
        #expect(await refusal { _ = try await rig.client.submit(two, approval: forOne) }
                == "The confirmation was for 1 device, not 2 devices. Nothing was sent.")
        let elsewhere = try MDMCommand.ConfirmedAction.apple(.release).answered(destination: MDMCommand.Destination("apple|other"))
        #expect(await refusal { _ = try await rig.client.submit(release, approval: elsewhere) }
                == "The confirmation was for another organization or connection. Nothing was sent.")
        #expect(rig.server.requests.filter { $0.method == "POST" && $0.path == "/v1/orgDeviceActivities" }.isEmpty)

        let approval = try MDMCommand.ConfirmedAction.apple(.release).answered(destination: rig.client.commandDestination)
        #expect(try await rig.client.submit(release, approval: approval) == "ACT1")
        #expect(await refusal { _ = try await rig.client.submit(release, approval: approval) }?
            .hasPrefix("This confirmation was already used") == true)

        // one confirmation for 3 devices, sent as two activities (Unassign per server): each serial once
        let unassignA = try ABM.Activity(.unassign, serials: ["ZZTESTMAC001", "ZZTESTMAC002"], serverID: "S1")
        let unassignB = try ABM.Activity(.unassign, serials: ["ZZTESTMAC003"], serverID: "S2")
        let three = try MDMCommand.ConfirmedAction.apple(.unassign).answered(count: 3, destination: rig.client.commandDestination)
        _ = try await rig.client.submit(unassignA, approval: three)
        _ = try await rig.client.submit(unassignB, approval: three)
        #expect(await refusal { _ = try await rig.client.submit(unassignB, approval: three) }?
            .hasPrefix("This confirmation was already used") == true)
    }

    @Test func appleWritesAreRefusedUnderTests() async throws {
        let attempts = attemptLog()
        let rig = AppleRig(Apple.server { _ in nil }, commands: .refused(log: attempts))
        let release = try ABM.Activity(.release, serials: ["ZZTESTMAC001"])
        let approval = try MDMCommand.ConfirmedAction.apple(.release).answered(destination: rig.client.commandDestination)
        #expect(await refusal { _ = try await rig.client.submit(release, approval: approval) }
                == TestRun.CommandPolicy.appleWriteRefusal)
        #expect(rig.server.requests.isEmpty)
        #expect(attempts.attempts().count == 1)
    }

    @Test func theFieldLimitSaysOrFewer() throws {
        let target = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD001", id: "7", kind: .mobileDevice, managementID: "M")
        let confirmation = MDMCommand.Confirmation(.enableLostMode, plan: MDMCommand.enableLostMode.plan(for: [target], on: .jamfPro),
                                                   on: .jamfPro, connectionName: "Lab")
        let exactly = MDMCommand.Parameters(message: String(repeating: "a", count: MDMCommand.Parameters.maximumLength))
        #expect(confirmation.problem(parameters: exactly) == nil)
        let over = MDMCommand.Parameters(message: String(repeating: "a", count: MDMCommand.Parameters.maximumLength + 1))
        #expect(confirmation.problem(parameters: over) == "Keep each field to 500 characters or fewer.")
    }
}
