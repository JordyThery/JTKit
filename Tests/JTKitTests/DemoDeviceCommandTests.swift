import CryptoKit
import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// 1.17.0: demo mode’s built-in device management in Apple Business (opt-in),
// Activation Lock set per device, and Lost Mode on the demo Jamf Pro. Every
// answer comes from the demo servers inside the test.

@MainActor
private struct DemoAppleRig {
    let server = DemoAppleBusinessServer(organization: .contoso)
    let time = VirtualTime()
    let client: ABM.Client

    init(builtIn: Bool = true) {
        if builtIn { server.addBuiltInDeviceManagement() }
        let key = P256.Signing.PrivateKey()
        let network = DemoNetwork(servers: [
            DemoAppleSignInServer.host: DemoAppleSignInServer(keys: [Connection.demoAppleBusiness.clientID: key.publicKey]),
            ABM.Service.business.host: server,
        ])
        let recorder = ABM.recorder(.business, session: network.session, log: nil, connection: "Contoso (Demo)")
        let time = time
        let pem = key.pemRepresentation
        let tokens = ABM.TokenProvider(service: .business, clientID: Connection.demoAppleBusiness.clientID,
                                       keyID: Connection.demoAppleBusiness.keyID, privateKey: { pem },
                                       recorder: recorder, now: { time.now })
        // as in demo mode: no rate limit, so never refused under tests
        client = ABM.Client(service: .business, tokens: tokens, recorder: recorder, rateLimit: nil,
                            sleep: { try await time.sleep($0) }, random: { 0 }, now: { time.now })
    }

    func send(_ command: MDMCommand, _ devices: [DemoWorld.Device],
              parameters: MDMCommand.Parameters = .init()) async throws -> MDMCommand.Result {
        let targets = devices.map {
            MDMCommand.Target.appleBusiness(serial: $0.serial, kind: $0.isComputer ? .computer : .mobileDevice,
                                            supervised: true)
        }
        let plan = command.plan(for: targets, on: .appleBusiness)
        let approval = try MDMCommand.Confirmation(command, plan: plan, on: .appleBusiness, connectionName: "Contoso (Demo)",
                                                   destination: client.commandDestination)
            .approve(typedCount: plan.receiving.count > 1 ? "\(plan.receiving.count)" : "", parameters: parameters)
        return try await client.send(command, to: plan.receiving, approval: approval)
    }
}

private let builtIn = DemoWorld.builtInDevices
private var mac: DemoWorld.Device { builtIn[0] }
private var iPad: DemoWorld.Device { builtIn[1] }
private var iPhone: DemoWorld.Device { builtIn[2] }

@MainActor
@Suite("1.17.0: demo built-in device management")
struct DemoDeviceCommandTests {
    @Test("1.17.2: the list names families as Apple does, and its Mac reads as a Mac")
    func familiesAsApple() async throws {
        let devices = try await DemoAppleRig().client.appleManagedDevices()
        for device in builtIn {
            let managed = try #require(devices[device.serial])
            #expect(managed.productFamily == device.family.managedFamily)
            #expect(managed.isMac == (device.family == .mac))
        }
        #expect(DemoWorld.Family.allCases.map(\.managedFamily)
                == ["PRODUCT_FAMILY_MAC", "PRODUCT_FAMILY_IPHONE", "PRODUCT_FAMILY_IPAD"])
    }

    @Test func theDevicesAreOptIn() async throws {
        #expect(builtIn.map(\.number) == [43, 44, 45])
        #expect(builtIn.map(\.family) == [.mac, .iPad, .iPhone])
        #expect(DemoWorld.devices.count == 42, "other apps see the same devices")
        let plain = DemoAppleRig(builtIn: false)
        #expect(try await plain.client.appleManagedDevices().isEmpty)
        #expect(try await plain.client.mdmServers().map(\.name) == ["Contoso Jamf Pro", "Contoso Intune"])
        #expect(try await plain.client.activationLock(serial: DemoWorld.devices[0].serial)?.isLocked == false)

        let rig = DemoAppleRig()
        let devices = try await rig.client.appleManagedDevices()
        #expect(Set(devices.keys) == Set(builtIn.map(\.serial)))
        let servers = try await rig.client.mdmServers()
        #expect(servers.last?.isAppleManagement == true)
        let managed = try #require(devices[iPhone.serial])
        let detail = try #require(try await rig.client.appleManagedDeviceDetails(id: managed.id))
        #expect(detail.isInLostMode == true && detail.isSupervised == true)
        #expect(try await rig.client.activationLock(serial: iPhone.serial)?.isLocked == true)
    }

    @Test func activationLockIsSetPerDevice() async throws {
        let rig = DemoAppleRig(builtIn: false)
        let device = DemoWorld.devices[1]
        rig.server.setActivationLock(true, serial: device.serial)
        #expect(try await rig.client.activationLock(serial: device.serial)?.isLocked == true)
        rig.server.setActivationLock(true, lockType: "MDM", serial: device.serial)
        #expect(try await rig.client.activationLock(serial: device.serial) == ABM.ActivationLock(isLocked: true, lockType: "MDM"))
        rig.server.setActivationLock(false, serial: device.serial)
        #expect(try await rig.client.activationLock(serial: device.serial)?.isLocked == false)
        rig.server.setActivationLock(nil, serial: device.serial)
        #expect(try await rig.client.activationLock(serial: device.serial) == nil, "no isLocked: unknown")
        #expect(try await rig.client.activationLock(serial: DemoWorld.devices[2].serial)?.isLocked == false)
    }

    @Test func lockIsAcknowledgedAndASecondLockRefused() async throws {
        let rig = DemoAppleRig()
        let first = try await rig.send(.lockComputer, [mac], parameters: .init(message: "Locked by IT"))
        #expect(first.outcomes.map(\.outcome) == [.acknowledged])
        #expect(rig.server.isLocked(serial: mac.serial) == true)
        let second = try await rig.send(.lockComputer, [mac])
        guard case .failed(let message) = second.outcomes.first?.outcome else { Issue.record("expected a refusal"); return }
        #expect(message.contains("already locked"))
        #expect(rig.server.commandTypes == ["DEVICE_LOCK", "DEVICE_LOCK"])
    }

    @Test("1.17.3: every built-in-managed demo device reads as supervised, the Mac too")
    func everyDemoDeviceIsSupervised() async throws {
        let rig = DemoAppleRig()
        let devices = try await rig.client.appleManagedDevices()
        for device in builtIn {
            let id = try #require(devices[device.serial]?.id)
            #expect(try await rig.client.appleManagedDeviceDetails(id: id)?.isSupervised == true)
        }
    }

    @Test func theIPadNeverAnswers() async throws {
        let rig = DemoAppleRig()
        let result = try await rig.send(.clearPasscode, [iPad])
        #expect(result.outcomes.map(\.outcome) == [.waitingForDevice])
        let enable = try await rig.send(.enableLostMode, [iPad], parameters: .init(message: "Call IT"))
        #expect(enable.outcomes.map(\.outcome) == [.waitingForDevice])
        #expect(rig.server.isInLostMode(serial: iPad.serial) == false)
    }

    @Test func lostModeOnTheDemoDevices() async throws {
        let rig = DemoAppleRig()
        // the iPhone is in Lost Mode: Clear Passcode is refused with Apple’s 12078
        let clear = try await rig.send(.clearPasscode, [iPhone])
        #expect(clear.outcomes.map(\.outcome) == [.failed(MDMCommand.inLostModeMessage)])
        let sound = try await rig.send(.playLostModeSound, [iPhone])
        #expect(sound.outcomes.map(\.outcome) == [.acknowledged])
        let disable = try await rig.send(.disableLostMode, [iPhone])
        #expect(disable.outcomes.map(\.outcome) == [.acknowledged])
        #expect(rig.server.isInLostMode(serial: iPhone.serial) == false)
        let enable = try await rig.send(.enableLostMode, [iPhone], parameters: .init(phoneNumber: "+1 555 0100"))
        #expect(enable.outcomes.map(\.outcome) == [.acknowledged])
        #expect(rig.server.isInLostMode(serial: iPhone.serial) == true)
    }

    @Test func unknownSerialsAreRejected() async throws {
        let rig = DemoAppleRig()
        let stranger = DemoWorld.devices[0]
        let result = try await rig.send(.wipeComputer, [stranger])
        // as Apple answers: no execution to follow, no reason (1.17.1)
        #expect(result.outcomes.map(\.outcome) == [.rejected(nil)])
        #expect(result.executions.isEmpty && result.warning == nil)
    }

    @Test func appleSchoolManagerHasNoCommandExecutions() async throws {
        let school = DemoAppleBusinessServer(organization: .academy)
        school.addBuiltInDeviceManagement()
        let response = school.respond(to: DemoRequest(method: "GET",
                                                      url: URL(string: "https://api-school.apple.com/v1/mdmCommandExecutions/x")!,
                                                      headers: ["Authorization": "Bearer demo-apple-\(ABM.Service.school.scope)-1"]))
        #expect(response.status == 404)
        #expect(school.isInLostMode(serial: iPhone.serial) == nil)
    }

    @Test func jamfProLostMode() async throws {
        let demo = DemoJamfProServer()
        let network = DemoNetwork(servers: [DemoWorld.jamfProHost: demo])
        let source = DemoSource(connection: .demoJamfPro, session: network.session)
        let client = try JamfPlatform.Client(connection: source.connection, secret: source.secret,
                                             recorder: RequestRecorder(session: source.session, log: nil), sleep: { _ in })
        let device = try #require(DemoWorld.devices(managedBy: .jamfPro).first { $0.family == .iPad })
        let target = MDMCommand.Target.jamfPro(serial: device.serial, id: "\(device.number)", kind: .mobileDevice,
                                               managementID: device.managementID)
        func approval(_ command: MDMCommand, _ parameters: MDMCommand.Parameters = .init()) throws -> MDMCommand.Confirmation.Approval {
            try MDMCommand.Confirmation(command, plan: command.plan(for: [target], on: .jamfPro), on: .jamfPro,
                                        connectionName: "Contoso Jamf Pro (Demo)", destination: client.commandDestination)
                .approve(parameters: parameters)
        }
        #expect(demo.isInLostMode(serial: device.serial) == false)
        _ = try await client.send(.enableLostMode, to: [target], approval: try approval(.enableLostMode, .init(message: "Lost")))
        #expect(demo.isInLostMode(serial: device.serial) == true)
        let read = try await client.mobileDevice(serial: device.serial, sections: [.general, .hardware, .security]).record
        #expect(read?.security?.lostModeEnabled == true)
        _ = try await client.send(.playLostModeSound, to: [target], approval: try approval(.playLostModeSound))
        _ = try await client.send(.disableLostMode, to: [target], approval: try approval(.disableLostMode))
        #expect(demo.isInLostMode(serial: device.serial) == false)
        #expect(demo.commands.map(\.command) == ["ENABLE_LOST_MODE", "PLAY_LOST_MODE_SOUND", "DISABLE_LOST_MODE"])
        demo.setLostMode(true, serial: device.serial)
        #expect(demo.isInLostMode(serial: device.serial) == true)
    }
}
