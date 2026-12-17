import CryptoKit
import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// 1.17.0: device commands through Apple Business’s built-in device
// management, Lost Mode on Jamf Pro and Apple Business, approvals tied to one
// organization or connection and used once, and Activation Lock that Apple
// doesn’t report reading as unknown. Made-up serials and hosts; no real
// network: every answer comes from a fake Apple or Jamf Pro.

private let mac = MDMCommand.Target.appleBusiness(serial: "ZZTESTMAC001", kind: .computer)
private let iPad = MDMCommand.Target.appleBusiness(serial: "ZZTESTPAD001", kind: .mobileDevice, supervised: true)

/// Apple’s answer to a send (201).
private func created(_ id: String = "EXEC1", type: String = "DEVICE_LOCK", accepted: Int = 1, rejected: Int = 0) -> MockResponse {
    .json(201, #"{"data":{"type":"mdmCommandExecutions","id":"\#(id)","attributes":{"commandType":"\#(type)","channel":"DEVICE","devicesAccepted":\#(accepted),"devicesRejected":\#(rejected)}},"links":{"self":"x"}}"#)
}

/// Apple’s status answer; `devices` are (serial, status, errorCode?).
private func status(_ id: String = "EXEC1", pending: Int, devices: [(String, String, Int?)]) -> MockResponse {
    let items = devices.map { serial, word, code -> String in
        let chain = code.map { #","errorChain":[{"localizedDescription":"Refused.","errorCode":\#($0),"errorDomain":"MCMDMErrorDomain"}]"# } ?? ""
        return #"{"serialNumber":"\#(serial)","status":"\#(word)"\#(chain)}"#
    }
    let acknowledged = devices.filter { $0.1 == "Acknowledged" }.count
    return .json(200, #"{"data":{"type":"mdmCommandExecutions","id":"\#(id)","attributes":{"statusSummary":{"total":\#(devices.count),"pending":\#(pending),"acknowledged":\#(acknowledged),"error":0},"perDeviceStatus":[\#(items.joined(separator: ","))]}}}"#)
}

private func isSend(_ request: RecordedRequest) -> Bool {
    request.method == "POST" && request.path == "/v1/mdmCommandExecutions"
}

private func isStatus(_ request: RecordedRequest) -> Bool {
    request.method == "GET" && request.path.hasPrefix("/v1/mdmCommandExecutions/")
}

@MainActor
private func approve(_ command: MDMCommand, _ targets: [MDMCommand.Target], on client: ABM.Client,
                     typed: String = "", parameters: MDMCommand.Parameters = .init()) throws -> MDMCommand.Confirmation.Approval {
    let plan = command.plan(for: targets, on: .appleBusiness)
    let confirmation = MDMCommand.Confirmation(command, plan: plan, on: .appleBusiness, connectionName: "Lab Org",
                                               destination: client.commandDestination)
    return try confirmation.approve(typedCount: typed, parameters: parameters)
}

@MainActor
private func refusal(_ body: () async throws -> Void) async -> String? {
    do {
        try await body()
        Issue.record("Expected a refusal")
    } catch let refusal as MDMCommand.Refusal {
        return refusal.message
    } catch {
        return error.localizedDescription
    }
    return nil
}

// MARK: - The rules

@MainActor
@Suite("1.17.0: the command rules")
struct Release117RuleTests {
    @Test func appleBusinessReachesTheRightDevices() {
        #expect(MDMCommand.lockComputer.applies(to: .computer, on: .appleBusiness))
        #expect(!MDMCommand.lockComputer.applies(to: .mobileDevice, on: .appleBusiness))
        #expect(MDMCommand.clearPasscode.applies(to: .mobileDevice, on: .appleBusiness))
        #expect(MDMCommand.wipeComputer.applies(to: .computer, on: .appleBusiness))
        #expect(MDMCommand.wipeMobile.applies(to: .mobileDevice, on: .appleBusiness))
        for command in [MDMCommand.enableLostMode, .disableLostMode, .playLostModeSound] {
            #expect(command.applies(to: .mobileDevice, on: .appleBusiness))
            #expect(command.applies(to: .mobileDevice, on: .jamfPro))
            #expect(!command.applies(to: .computer, on: .jamfPro))
            #expect(!command.applies(to: .mobileDevice, on: .jamfSchool), "Jamf School’s API has no Lost Mode")
            #expect(!command.applies(to: .mobileDevice, on: .intune), "enabling Lost Mode is Graph beta only")
            #expect(command.intuneRequest(deviceID: "x") == nil)
            #expect(command.privilege(for: .mobileDevice) == .sendMobileDeviceLostModeCommand)
            // 1.17.1: v2/mdm/commands also needs View MDM command information
            #expect(command.privileges(for: .mobileDevice) == [.sendMobileDeviceLostModeCommand, .viewMDMCommandInformation])
        }
        for command in [MDMCommand.blankPush, .renewProfile, .restartMobile, .unmanage, .deleteRecord, .updateInventory] {
            #expect(!command.applies(to: .computer, on: .appleBusiness) && !command.applies(to: .mobileDevice, on: .appleBusiness))
            #expect(ABM.commandType(command) == nil)
        }
    }

    @Test func theThreeSecretCommandsAreNeverSent() {
        // Apple's Set Recovery Lock, Set Firmware Password and Rotate FileVault Key have no command here
        let types = MDMCommand.allCases.compactMap(ABM.commandType)
        #expect(Set(types) == ["DEVICE_LOCK", "ERASE_DEVICE", "CLEAR_PASSCODE", "ENABLE_LOST_MODE", "DISABLE_LOST_MODE", "PLAY_LOST_MODE_SOUND"])
    }

    @Test func confirmations() {
        let destination = MDMCommand.Destination("apple|x")
        let macs = (1...2).map { MDMCommand.Target.appleBusiness(serial: "ZZTESTMAC00\($0)", kind: .computer) }
        let lock = MDMCommand.Confirmation(.lockComputer, plan: MDMCommand.lockComputer.plan(for: macs, on: .appleBusiness),
                                           on: .appleBusiness, connectionName: "Lab Org", destination: destination)
        #expect(lock.connectionLine == "On “Lab Org”.")
        #expect(lock.typedCount == 2)
        #expect(lock.isDestructive)
        #expect(!lock.asksPINTwice, "Apple’s lock takes no PIN")
        #expect(lock.message == MDMCommand.lockComputer.consequence(on: .appleBusiness))
        let oneLock = MDMCommand.Confirmation(.lockComputer, plan: MDMCommand.lockComputer.plan(for: [mac], on: .appleBusiness),
                                              on: .appleBusiness, connectionName: "Lab Org", destination: destination)
        #expect(oneLock.connectionLine == "On “Lab Org”." && oneLock.typedCount == nil && oneLock.title == "Lock Computer — ZZTESTMAC001")
        let clear = MDMCommand.Confirmation(.clearPasscode, plan: MDMCommand.clearPasscode.plan(for: [iPad], on: .appleBusiness),
                                            on: .appleBusiness, connectionName: "Lab Org", destination: destination)
        #expect(clear.connectionLine == nil && !clear.isDestructive && clear.typedCount == nil)
        let wipe = MDMCommand.Confirmation(.wipeComputer, plan: MDMCommand.wipeComputer.plan(for: macs, on: .appleBusiness),
                                           on: .appleBusiness, connectionName: "Lab Org", destination: destination)
        #expect(wipe.typedCount == 2 && wipe.connectionLine == "On “Lab Org”.")
        #expect(wipe.message.contains("Apple Business no longer manages it"))
        let iPads = (1...3).map { MDMCommand.Target.appleBusiness(serial: "ZZTESTPAD00\($0)", kind: .mobileDevice) }
        let lost = MDMCommand.Confirmation(.enableLostMode, plan: MDMCommand.enableLostMode.plan(for: iPads, on: .jamfPro),
                                           on: .jamfPro, connectionName: "Lab Jamf", destination: destination)
        #expect(lost.isDestructive && lost.connectionLine == "On “Lab Jamf”." && lost.typedCount == nil)
        // Jamf Pro’s rules are unchanged
        let jamfLock = MDMCommand.Confirmation(.lockComputer, plan: MDMCommand.lockComputer.plan(for: macs, on: .jamfPro),
                                               on: .jamfPro, connectionName: "Lab Jamf")
        #expect(jamfLock.connectionLine == nil && jamfLock.typedCount == nil && jamfLock.asksPINTwice)
    }

    @Test func lostModeNeedsAMessageOrAPhoneNumber() throws {
        let confirmation = MDMCommand.Confirmation(.enableLostMode, plan: MDMCommand.enableLostMode.plan(for: [iPad], on: .appleBusiness),
                                                   on: .appleBusiness, connectionName: "Lab Org", destination: .init("x"))
        #expect(confirmation.problem() == "Enter a message, a phone number or both.")
        #expect(confirmation.problem(parameters: .init(message: "   ")) == "Enter a message, a phone number or both.")
        #expect(confirmation.problem(parameters: .init(phoneNumber: "+1 555 0100")) == nil)
        #expect(confirmation.problem(parameters: .init(message: String(repeating: "a", count: 501))) != nil)
        let approval = try confirmation.approve(parameters: .init(message: " Call us ", footnote: "Lab"))
        #expect(approval.parameters == .init(message: "Call us", phoneNumber: "", footnote: "Lab"))
        #expect(!String(describing: approval).contains("Call us"))
        #expect(!String(describing: approval.parameters).contains("Call us"))
    }

    @Test func unsupervisedDevicesAreSkipped() {
        let unsupervised = MDMCommand.Target.appleBusiness(serial: "ZZTESTPAD009", kind: .mobileDevice, supervised: false)
        let unknown = MDMCommand.Target.appleBusiness(serial: "ZZTESTPAD008", kind: .mobileDevice)
        let plan = MDMCommand.enableLostMode.plan(for: [iPad, unsupervised, unknown], on: .appleBusiness)
        #expect(plan.receiving.map(\.serial) == ["ZZTESTPAD001", "ZZTESTPAD008"])
        #expect(plan.skipped.map(\.reason) == [.notSupervised])
        #expect(plan.explanation() == "3 selected, 2 will receive the command; 1 isn’t supervised.")
        // Wipe doesn’t need supervision
        #expect(MDMCommand.wipeMobile.plan(for: [unsupervised], on: .appleBusiness).receiving.count == 1)
    }

    @Test func statusSummaryAndLines() {
        let result = MDMCommand.Result(command: "Lock Computer", outcomes: [
            .init(target: mac, outcome: .acknowledged),
            .init(target: .appleBusiness(serial: "ZZTESTMAC002", kind: .computer), outcome: .acknowledged),
            .init(target: .appleBusiness(serial: "ZZTESTMAC003", kind: .computer), outcome: .waitingForDevice),
        ])
        #expect(result.statusSummary == "2 acknowledged, 1 waiting for the device.")
        #expect(result.sent.count == 3)
        #expect(result.problems == "ZZTESTMAC003: waiting for the device.")
        #expect(MDMCommand.Outcome.unconfirmed.line == "Apple Business didn’t confirm the command. It may have been sent: check the device in Apple Business before sending it again.")
        #expect(!MDMCommand.Outcome.unconfirmed.reachedDevice && !MDMCommand.Outcome.rejected(nil).reachedDevice)
    }

    @Test func theActionEntry() {
        let log = ActivityLog()
        log.recordCommand("Lock Computer", outcomes: [.init(target: mac, outcome: .acknowledged)],
                          service: "Apple Business", connection: "Lab Org")
        #expect(log.entries.last?.detail == "Sent Lock Computer to 1 device")
        #expect(log.entries.last?.isWarning == false && log.entries.last?.isFailure == false)
        log.recordCommand("Lock Computer", outcomes: [.init(target: mac, outcome: .waitingForDevice)],
                          service: "Apple Business", connection: "Lab Org")
        #expect(log.entries.last?.isWarning == true && log.entries.last?.isFailure == false)
        log.recordCommand("Lock Computer", outcomes: [.init(target: mac, outcome: .unconfirmed)],
                          service: "Apple Business", connection: "Lab Org")
        #expect(log.entries.last?.isWarning == true && log.entries.last?.isFailure == false)
        #expect(log.entries.last?.detail == "Lock Computer not confirmed for 1 device")
        log.recordCommand("Lock Computer", outcomes: [.init(target: mac, outcome: .rejected("Not managed."))],
                          service: "Apple Business", connection: "Lab Org")
        #expect(log.entries.last?.isFailure == true)
    }
}

// MARK: - Apple Business command executions

@MainActor
@Suite("1.17.0: Apple Business command executions")
struct AppleCommandExecutionTests {
    @Test func lockIsSentOnceAndAcknowledged() async throws {
        let reads = Locked(0)
        let rig = AppleRig(Apple.server { request in
            if isSend(request) { return created() }
            if isStatus(request) {
                let count = reads.withLock { $0 += 1; return $0 }
                return count == 1 ? status(pending: 1, devices: [("ZZTESTMAC001", "Pending", nil)])
                                  : status(pending: 0, devices: [("ZZTESTMAC001", "Acknowledged", nil)])
            }
            return nil
        })
        let approval = try approve(.lockComputer, [mac], on: rig.client,
                                   parameters: .init(message: "Locked by IT", phoneNumber: "+1 555 0100", footnote: "ignored"))
        let result = try await rig.client.send(.lockComputer, to: [mac], approval: approval)
        #expect(result.outcomes.map(\.outcome) == [.acknowledged])
        #expect(result.statusSummary == "1 acknowledged.")
        #expect(result.executions == [MDMCommand.Execution(id: "EXEC1", serials: ["ZZTESTMAC001"], devicesAccepted: 1, devicesRejected: 0)])
        let sends = rig.api.filter(isSend)
        #expect(sends.count == 1)
        let body = Apple.json(sends.first?.body)
        let attributes = (body["data"] as? [String: Any])?["attributes"] as? [String: Any] ?? [:]
        #expect(attributes["commandType"] as? String == "DEVICE_LOCK")
        #expect(attributes["channel"] as? String == "DEVICE")
        #expect((attributes["targets"] as? [[String: String]]) == [["serialNumber": "ZZTESTMAC001"]])
        #expect((attributes["commandParam"] as? [String: String]) == ["message": "Locked by IT", "phoneNumber": "+1 555 0100"],
                "Lock takes no footnote")
        // the first status read waits 2 s
        #expect(rig.time.waits.first == 2)
        // the message and phone number never reach the activity log
        let export = ActivityLogExport.text(rig.log.entries, masked: false)
        #expect(!export.contains("Locked by IT") && !export.contains("555 0100"))
        #expect(export.contains("mdmCommandExecutions"))
    }

    @Test func theApprovalIsCheckedBeforeAnythingIsSent() async throws {
        let rig = AppleRig(Apple.server { isSend($0) ? created() : nil })
        let other = AppleRig(Apple.server(), clientID: "BUSINESSAPI.other")
        #expect(await refusal { _ = try await rig.client.send(.wipeComputer, to: [mac], approval: nil) }
                == "Wipe Computer needs a confirmation first. Nothing was sent.")
        let forOther = try approve(.wipeComputer, [mac], on: other.client)
        #expect(await refusal { _ = try await rig.client.send(.wipeComputer, to: [mac], approval: forOther) }
                == "The confirmation was for another organization or connection. Nothing was sent.")
        let forOne = try approve(.wipeComputer, [mac], on: rig.client)
        let two = [mac, .appleBusiness(serial: "ZZTESTMAC002", kind: .computer)]
        #expect(await refusal { _ = try await rig.client.send(.wipeComputer, to: two, approval: forOne) }
                == "The confirmation was for 1 device, not 2 devices. Nothing was sent.")
        let forLock = try approve(.lockComputer, [mac], on: rig.client)
        #expect(await refusal { _ = try await rig.client.send(.wipeComputer, to: [mac], approval: forLock) }
                == "The confirmation was for another action. Nothing was sent.")
        // a confirmation that names no organization
        let unbound = try MDMCommand.Confirmation(.wipeComputer, plan: MDMCommand.wipeComputer.plan(for: [mac], on: .appleBusiness),
                                                  on: .appleBusiness, connectionName: "Lab Org").approve()
        #expect(await refusal { _ = try await rig.client.send(.wipeComputer, to: [mac], approval: unbound) }
                == "The confirmation doesn’t say which organization or connection it is for. Nothing was sent.")
        #expect(rig.api.filter(isSend).isEmpty)
    }

    @Test func anApprovalIsUsedOnce() async throws {
        let rig = AppleRig(Apple.server { request in
            if isSend(request) { return created(type: "ERASE_DEVICE") }
            if isStatus(request) { return status(pending: 0, devices: [("ZZTESTMAC001", "Acknowledged", nil)]) }
            return nil
        })
        let approval = try approve(.wipeComputer, [mac], on: rig.client)
        _ = try await rig.client.send(.wipeComputer, to: [mac], approval: approval)
        #expect(await refusal { _ = try await rig.client.send(.wipeComputer, to: [mac], approval: approval) }
                == "This confirmation was already used. Confirm the command again to send it. Nothing was sent.")
        #expect(rig.api.filter(isSend).count == 1)
    }

    @Test func appleSchoolManagerHasNoCommands() async throws {
        let rig = AppleRig(Apple.server(), service: .school, clientID: "SCHOOLAPI.abc")
        let approval = try approve(.wipeComputer, [mac], on: rig.client)
        #expect(await refusal { _ = try await rig.client.send(.wipeComputer, to: [mac], approval: approval) }
                == "Apple School Manager has no device commands. Nothing was sent.")
        #expect(rig.server.requests.isEmpty)
    }

    @Test func refusedUnderTestsBeforeAnythingIsSent() async throws {
        let attempts = TestRun.AttemptLog(fileURL: FileManager.default.temporaryDirectory
            .appending(path: "jtkit-\(UUID().uuidString)/attempts.jsonl"))
        let rig = AppleRig(Apple.server(), commands: .refused(log: attempts))
        let approval = try approve(.wipeComputer, [mac], on: rig.client)
        do {
            _ = try await rig.client.send(.wipeComputer, to: [mac], approval: approval)
            Issue.record("Expected a refusal under tests")
        } catch let refusal as TestRun.Refusal {
            #expect(refusal.message == TestRun.CommandPolicy.refusal)
        }
        #expect(rig.server.requests.isEmpty)
        #expect(attempts.attempts().map(\.what) == ["Apple Business Wipe Computer: POST api-business.apple.com/v1/mdmCommandExecutions"])
    }

    @Test func forbiddenNamesThePermission() async throws {
        let rig = AppleRig(Apple.server { isSend($0) ? Apple.error(403, code: "FORBIDDEN", title: "Request not authorized") : nil })
        let result = try await rig.client.send(.clearPasscode, to: [iPad], approval: try approve(.clearPasscode, [iPad], on: rig.client))
        #expect(result.outcomes.map(\.outcome) == [.failed(ABM.commandForbiddenMessage)])
        #expect(ABM.commandForbiddenMessage.contains("View and manage devices using built-in device management"))
        #expect(rig.api.filter(isSend).count == 1)
    }

    @Test(arguments: [500, 502, 503])
    func aServerErrorIsNeverRepeated(status code: Int) async throws {
        let rig = AppleRig(Apple.server { isSend($0) ? Apple.error(code) : nil })
        let result = try await rig.client.send(.wipeComputer, to: [mac], approval: try approve(.wipeComputer, [mac], on: rig.client))
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed])
        #expect(rig.api.filter(isSend).count == 1)
        #expect(rig.api.filter(isStatus).isEmpty)
        #expect(result.problems == "ZZTESTMAC001: \(MDMCommand.unconfirmedMessage)")
    }

    @Test func aDroppedConnectionIsNeverRepeated() async throws {
        // a thrown handler drops the connection
        let dropping = AppleRig(MockServer { request in
            if request.path == Apple.tokenPath { return .json(200, tokenJSON(Apple.token, expiresIn: 3600)) }
            if isSend(request) { throw URLError(.networkConnectionLost) }
            return Apple.error(404)
        })
        let result = try await dropping.client.send(.wipeComputer, to: [mac],
                                                    approval: try approve(.wipeComputer, [mac], on: dropping.client))
        #expect(result.outcomes.map(\.outcome) == [.unconfirmed])
        #expect(dropping.api.filter(isSend).count == 1)
    }

    @Test func a429IsRetriedBecauseNothingWasDone() async throws {
        let sends = Locked(0)
        let rig = AppleRig(Apple.server { request in
            if isSend(request) {
                let count = sends.withLock { $0 += 1; return $0 }
                return count == 1 ? .json(429, "{}", headers: ["Retry-After": "5"]) : created(type: "ERASE_DEVICE")
            }
            if isStatus(request) { return status(pending: 0, devices: [("ZZTESTMAC001", "Acknowledged", nil)]) }
            return nil
        })
        let result = try await rig.client.send(.wipeComputer, to: [mac], approval: try approve(.wipeComputer, [mac], on: rig.client))
        #expect(result.outcomes.map(\.outcome) == [.acknowledged])
        #expect(rig.api.filter(isSend).count == 2)
    }

    @Test(arguments: [400, 409, 422])
    func applesDetailIsShown(status code: Int) async throws {
        let rig = AppleRig(Apple.server { isSend($0) ? Apple.error(code, code: "ENTITY_ERROR", title: "Invalid", detail: "A lock is pending.") : nil })
        let result = try await rig.client.send(.lockComputer, to: [mac], approval: try approve(.lockComputer, [mac], on: rig.client))
        guard case .failed(let message) = result.outcomes.first?.outcome else { Issue.record("expected failed"); return }
        #expect(message.contains("A lock is pending.") && message.contains("HTTP \(code)"))
        #expect(rig.api.filter(isSend).count == 1)
    }

    @Test func moreThan100DevicesGoInGroups() async throws {
        let targets = (1...150).map { MDMCommand.Target.appleBusiness(serial: String(format: "ZZTESTMAC%03d", $0), kind: .computer) }
        let rig = AppleRig(Apple.server { request in
            if isSend(request) {
                let count = ((Apple.json(request.body)["data"] as? [String: Any])?["attributes"] as? [String: Any])?["targets"] as? [Any]
                return created(UUID().uuidString.replacingOccurrences(of: "-", with: ""), type: "ERASE_DEVICE", accepted: count?.count ?? 0)
            }
            if isStatus(request) { return status(pending: 0, devices: []) }
            return nil
        })
        let approval = try approve(.wipeComputer, targets, on: rig.client, typed: "150")
        let result = try await rig.client.send(.wipeComputer, to: targets, approval: approval)
        let sends = rig.api.filter(isSend)
        #expect(sends.count == 2)
        let sizes = sends.map { (((Apple.json($0.body)["data"] as? [String: Any])?["attributes"] as? [String: Any])?["targets"] as? [Any])?.count }
        #expect(sizes == [100, 50])
        #expect(result.executions.map(\.serials.count) == [100, 50])
    }

    @Test func aDeviceThatDoesntAnswerIsWaitingAfter30Seconds() async throws {
        let rig = AppleRig(Apple.server { request in
            if isSend(request) { return created() }
            if isStatus(request) { return status(pending: 1, devices: [("ZZTESTMAC001", "Pending", nil)]) }
            return nil
        })
        let result = try await rig.client.send(.lockComputer, to: [mac], approval: try approve(.lockComputer, [mac], on: rig.client))
        #expect(result.outcomes.map(\.outcome) == [.waitingForDevice])
        #expect(result.statusSummary == "1 waiting for the device.")
        #expect(rig.time.waits.reduce(0, +) <= 30.001)
        #expect(rig.time.waits.reduce(0, +) >= 29.999)
        #expect(rig.api.filter(isSend).count == 1)
    }

    @Test func theDevicesOwnErrorsAndUnknownWords() async throws {
        let other = MDMCommand.Target.appleBusiness(serial: "ZZTESTPAD002", kind: .mobileDevice, supervised: true)
        let third = MDMCommand.Target.appleBusiness(serial: "ZZTESTPAD003", kind: .mobileDevice, supervised: true)
        let rig = AppleRig(Apple.server { request in
            if isSend(request) { return created(type: "CLEAR_PASSCODE", accepted: 3) }
            if isStatus(request) {
                return status(pending: 0, devices: [("ZZTESTPAD001", "Error", 12078), ("ZZTESTPAD002", "Error", 12064),
                                                    ("ZZTESTPAD003", "NotNow", nil)])
            }
            return nil
        })
        let targets = [iPad, other, third]
        let result = try await rig.client.send(.clearPasscode, to: targets,
                                               approval: try approve(.clearPasscode, targets, on: rig.client))
        #expect(result.outcomes.map(\.outcome) == [.failed(MDMCommand.inLostModeMessage),
                                                   .failed("Refused. (MCMDMErrorDomain 12064)"), .reported("NotNow")])
        #expect(MDMCommand.inLostModeMessage == "The device is in Lost Mode. Disable Lost Mode first.")
    }

    @Test func rejectedByCountOnlyIsntGuessed() async throws {
        let second = MDMCommand.Target.appleBusiness(serial: "ZZTESTMAC002", kind: .computer)
        let rig = AppleRig(Apple.server { request in
            if isSend(request) { return created(type: "ERASE_DEVICE", accepted: 1, rejected: 1) }
            if isStatus(request) { return status(pending: 0, devices: [("ZZTESTMAC001", "Acknowledged", nil)]) }
            return nil
        })
        let targets = [mac, second]
        let result = try await rig.client.send(.wipeComputer, to: targets,
                                               approval: try approve(.wipeComputer, targets, on: rig.client, typed: "2"))
        #expect(result.outcomes[0].outcome == .acknowledged)
        #expect(result.outcomes[1].outcome == .waitingForDevice)
        #expect(result.warning?.contains("didn’t accept 1 of the 2 devices, without saying which") == true)
        #expect(result.warning?.contains("ZZTESTMAC002") == true)
    }

    @Test func everyDeviceRejected() async throws {
        let rig = AppleRig(Apple.server { isSend($0) ? created(type: "ERASE_DEVICE", accepted: 0, rejected: 1) : nil })
        let result = try await rig.client.send(.wipeComputer, to: [mac], approval: try approve(.wipeComputer, [mac], on: rig.client))
        #expect(result.outcomes.map(\.outcome) == [.rejected(nil)])
        #expect(rig.api.filter(isStatus).isEmpty)
    }

    @Test func everyDeviceRejectedWithoutAnExecutionIsARefusal() async throws {
        // 1.17.1: Apple's answer for a device enrolled minutes ago: 201, no ID, no reason
        let rig = AppleRig(Apple.server { isSend($0) ? created("", type: "ENABLE_LOST_MODE", accepted: 0, rejected: 1) : nil })
        let target = MDMCommand.Target.appleBusiness(serial: "ZZTESTPAD001", kind: .mobileDevice, supervised: true)
        let result = try await rig.client.send(.disableLostMode, to: [target],
                                               approval: try approve(.disableLostMode, [target], on: rig.client))
        #expect(result.outcomes.map(\.outcome) == [.rejected(nil)])
        #expect(result.warning == nil && result.executions.isEmpty)
        #expect(rig.api.filter(isStatus).isEmpty)
        #expect(MDMCommand.Outcome.rejected(nil).line
                == "Apple Business didn’t accept it and gave no reason. This happens when a device has only just enrolled, or when a Mac is already locked or has a lock waiting.")
    }

    @Test func anAnswerWithoutExecutionThatRejectsNothingStaysSent() async throws {
        let rig = AppleRig(Apple.server { isSend($0) ? created("", type: "ERASE_DEVICE", accepted: 1, rejected: 0) : nil })
        let result = try await rig.client.send(.wipeComputer, to: [mac], approval: try approve(.wipeComputer, [mac], on: rig.client))
        #expect(result.outcomes.map(\.outcome) == [.sent])
        #expect(result.warning?.contains("returned no command to follow") == true)
    }

    @Test func stoppedWhileReadingTheStatusStaysSent() async throws {
        let server = Apple.server { request in
            if isSend(request) { return created() }
            if isStatus(request) { return status(pending: 1, devices: [("ZZTESTMAC001", "Pending", nil)]) }
            return nil
        }
        let time = VirtualTime()
        let pem = P256.Signing.PrivateKey().pemRepresentation
        let recorder = ABM.recorder(.business, session: server.session, log: nil, connection: "Lab Org")
        let tokens = ABM.TokenProvider(service: .business, clientID: "BUSINESSAPI.stop", keyID: "k", privateKey: { pem },
                                       recorder: recorder, now: { time.now })
        // the first wait (before the status read) is stopped
        let client = ABM.Client(service: .business, tokens: tokens, recorder: recorder,
                                sleep: { _ in throw CancellationError() }, random: { 0 }, now: { time.now },
                                commandsUnderTests: .allowed)
        let result = try await client.send(.lockComputer, to: [mac], approval: try approve(.lockComputer, [mac], on: client))
        #expect(result.outcomes.map(\.outcome) == [.waitingForDevice])
        #expect(result.sent.count == 1, "never failed: it was sent")
        #expect(result.warning == "Stopped while reading the status: Lock Computer was sent. Use Check Again to read it.")
        #expect(result.watchWasStopped)
    }

    @Test func checkAgainReadsOnce() async throws {
        let acknowledged = Locked(false)
        let rig = AppleRig(Apple.server { request in
            if isSend(request) { return created() }
            if isStatus(request) {
                return acknowledged.value ? status(pending: 0, devices: [("ZZTESTMAC001", "Acknowledged", nil)])
                                          : status(pending: 1, devices: [("ZZTESTMAC001", "Pending", nil)])
            }
            return nil
        })
        let first = try await rig.client.send(.lockComputer, to: [mac], approval: try approve(.lockComputer, [mac], on: rig.client))
        #expect(first.outcomes.map(\.outcome) == [.waitingForDevice])
        acknowledged.withLock { $0 = true }
        let reads = rig.api.filter(isStatus).count
        let again = try await rig.client.checkAgain(first)
        #expect(again.outcomes.map(\.outcome) == [.acknowledged])
        #expect(rig.api.filter(isStatus).count == reads + 1)
        #expect(rig.api.filter(isSend).count == 1, "Check Again never sends")
    }

    @Test func lostModeTextGoesInCommandParam() async throws {
        let rig = AppleRig(Apple.server { request in
            if isSend(request) { return created(type: "ENABLE_LOST_MODE") }
            if isStatus(request) { return status(pending: 0, devices: [("ZZTESTPAD001", "Acknowledged", nil)]) }
            return nil
        })
        let approval = try approve(.enableLostMode, [iPad], on: rig.client,
                                   parameters: .init(message: "Lost", phoneNumber: "", footnote: "Lab"))
        _ = try await rig.client.send(.enableLostMode, to: [iPad], approval: approval)
        let attributes = (Apple.json(rig.api.first(where: isSend)?.body)["data"] as? [String: Any])?["attributes"] as? [String: Any]
        #expect((attributes?["commandParam"] as? [String: String]) == ["message": "Lost", "footnote": "Lab"])
        #expect(attributes?["commandType"] as? String == "ENABLE_LOST_MODE")
    }

    @Test func erasingSendsNoOptions() throws {
        let body = try ABM.Client.commandBody(type: "ERASE_DEVICE", serials: ["ZZTESTMAC001"], command: .wipeComputer,
                                              parameters: .init(message: "x"))
        let attributes = (Apple.json(body)["data"] as? [String: Any])?["attributes"] as? [String: Any]
        #expect(attributes?["commandParam"] == nil)
    }

    @Test func aDeviceDetailsLostModeAndSupervision() throws {
        let json = #"{"lostModeStatus":"ENABLED","deviceLockStatus":"UNLOCKED","isSupervised":true}"#
        let detail = try JSONDecoder().decode(ABM.ManagedDeviceDetail.self, from: Data(json.utf8))
        #expect(detail.isInLostMode == true && detail.isLocked == false && detail.isSupervised == true)
        #expect(ABM.ManagedDeviceDetail().isInLostMode == nil)
    }

    @Test func activationLockWithoutIsLockedIsUnknown() async throws {
        let rig = AppleRig(Apple.server { request in
            if request.path.hasSuffix("/activationLockStatus") {
                return .json(200, #"{"data":{"type":"activationLockStatus","id":"ZZTESTMAC001","attributes":{"lockType":"NONE"}}}"#)
            }
            return nil
        })
        #expect(try await rig.client.activationLock(serial: "ZZTESTMAC001") == nil)
    }
}

// MARK: - Jamf Pro Lost Mode

@MainActor
@Suite("1.17.0: Lost Mode on Jamf Pro")
struct JamfProLostModeTests {
    private let target = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD001", id: "7", kind: .mobileDevice,
                                                   managementID: "MGMT-7")

    private func client(_ server: MockServer, base: String = "https://lost.jamfcloud.example",
                        log: ActivityLog? = nil) throws -> JamfPlatform.Client {
        try JamfPlatform.Client(baseURL: URL(string: base)!, scope: .organization, server: .jamfPro, signIn: .apiClient,
                                tokens: FixedToken("tok"),
                                recorder: RequestRecorder(session: server.session, log: log, service: "Jamf Pro"),
                                sleep: { _ in }, random: { 0 })
    }

    private func approve(_ command: MDMCommand, _ client: JamfPlatform.Client,
                         _ parameters: MDMCommand.Parameters = .init()) throws -> MDMCommand.Confirmation.Approval {
        try MDMCommand.Confirmation(command, plan: command.plan(for: [target], on: .jamfPro), on: .jamfPro,
                                    connectionName: "Lab Jamf", destination: client.commandDestination)
            .approve(parameters: parameters)
    }

    private func commandData(_ request: RecordedRequest) throws -> [String: Any] {
        let object = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(object["clientData"] as? [[String: String]] == [["managementId": "MGMT-7"]])
        return try #require(object["commandData"] as? [String: Any])
    }

    @Test func enableGoesToTheMDMCommandsWithItsText() async throws {
        // 1.17.1: v2/mdm/commands, never the Classic API
        let server = MockServer { _ in .json(201, #"[{"id":"c1","href":"/api/v2/mdm/commands/c1"}]"#) }
        let log = ActivityLog()
        let client = try client(server, log: log)
        let approval = try approve(.enableLostMode, client, .init(message: " Bring <back> & call ", phoneNumber: "555", footnote: "IT's"))
        let result = try await client.send(.enableLostMode, to: [target], approval: approval)
        #expect(result.outcomes.map(\.outcome) == [.sent])
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "POST")
        #expect(request.path == "/api/v2/mdm/commands")
        let data = try commandData(request)
        #expect(data["commandType"] as? String == "ENABLE_LOST_MODE")
        #expect(data["lostModeMessage"] as? String == "Bring <back> & call")
        #expect(data["lostModePhone"] as? String == "555")
        #expect(data["lostModeFootnote"] as? String == "IT's")
        #expect(!request.bodyString.contains("DeviceLocation"))
        #expect(!ActivityLogExport.text(log.entries, masked: false).contains("Bring"))
    }

    @Test func enableWithoutMessageOrPhoneSendsNothing() async throws {
        let server = MockServer { _ in .json(201, "[]") }
        let client = try client(server)
        // the confirmation refuses it before anything is sent
        #expect(throws: MDMCommand.Refusal.self) {
            _ = try approve(.enableLostMode, client, .init(footnote: "only this"))
        }
        #expect(server.requests.isEmpty)
    }

    @Test(arguments: [(MDMCommand.disableLostMode, "DISABLE_LOST_MODE"), (.playLostModeSound, "PLAY_LOST_MODE_SOUND")])
    func disableAndPlaySound(command: MDMCommand, type: String) async throws {
        let server = MockServer { _ in .json(201, "[]") }
        let client = try client(server)
        let result = try await client.send(command, to: [target], approval: try approve(command, client))
        #expect(result.outcomes.map(\.outcome) == [.sent])
        #expect(server.requests.map(\.path) == ["/api/v2/mdm/commands"])
        let data = try commandData(try #require(server.requests.first))
        #expect(data as NSDictionary == ["commandType": type] as NSDictionary)
    }

    @Test func aDeviceWithoutManagementIDIsSkipped() {
        let bare = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD002", id: "8", kind: .mobileDevice)
        let plan = MDMCommand.disableLostMode.plan(for: [bare], on: .jamfPro)
        #expect(plan.skipped.map(\.reason) == [.noManagementID])
    }

    @Test func theLostModePrivilegesIncludeViewingMDMCommands() {
        for command in [MDMCommand.enableLostMode, .disableLostMode, .playLostModeSound] {
            #expect(command.privileges(for: .mobileDevice) == [.sendMobileDeviceLostModeCommand, .viewMDMCommandInformation])
        }
    }

    @Test func overThePlatformAPIItGoesThroughPro() async throws {
        let server = MockServer { _ in .json(201, "[]") }
        let client = try JamfPlatform.Client(baseURL: URL(string: "https://us.api.jamfcloud.com")!,
                                             scope: .environment("EEEEEEEE-0000-4000-8000-00000000B117"),
                                             server: .platformAPI, signIn: .apiClient, tokens: FixedToken("tok"),
                                             recorder: RequestRecorder(session: server.session, log: nil, service: "Jamf Pro"),
                                             sleep: { _ in }, random: { 0 })
        _ = try await client.send(.disableLostMode, to: [target], approval: try approve(.disableLostMode, client))
        #expect(server.requests.map(\.path) == ["/pro/v2/mdm/commands"])
    }

    @Test func anApprovalForAnotherConnectionOrUsedTwiceIsRefused() async throws {
        let server = MockServer { _ in .json(201, "[]") }
        let client = try client(server)
        let other = try self.client(server, base: "https://other.jamfcloud.example")
        let forOther = try approve(.playLostModeSound, other)
        #expect(await refusal { _ = try await client.send(.playLostModeSound, to: [target], approval: forOther) }
                == "The confirmation was for another organization or connection. Nothing was sent.")
        #expect(await refusal { _ = try await client.send(.playLostModeSound, to: [target], approval: nil) }
                == "Play Lost Mode Sound needs a confirmation first. Nothing was sent.")
        let approval = try approve(.playLostModeSound, client)
        _ = try await client.send(.playLostModeSound, to: [target], approval: approval)
        #expect(await refusal { _ = try await client.send(.playLostModeSound, to: [target], approval: approval) }
                == "This confirmation was already used. Confirm the command again to send it. Nothing was sent.")
        #expect(server.requests.count == 1)
    }

    @Test func anApprovalWithoutDestinationIsRefusedForEveryCommandThatNeedsOne() async throws {
        // 2.0.0: Wipe and the other commands that need a confirmation are tied
        // to their connection too, as Lost Mode was from 1.17.0
        let server = MockServer { _ in .json(201, "{}") }
        let client = try client(server)
        let wipe = MDMCommand.Target.jamfPro(serial: "ZZTESTPAD001", id: "7", kind: .mobileDevice)
        let plan = MDMCommand.wipeMobile.plan(for: [wipe], on: .jamfPro)
        let unbound = try MDMCommand.Confirmation(.wipeMobile, plan: plan, on: .jamfPro, connectionName: "Lab Jamf").approve()
        #expect(await refusal { _ = try await client.send(.wipeMobile, to: [wipe], approval: unbound) }
                == "The confirmation doesn’t say which organization or connection it is for. Nothing was sent.")
        let bound = try MDMCommand.Confirmation(.wipeMobile, plan: plan, on: .jamfPro, connectionName: "Lab Jamf",
                                                destination: client.commandDestination).approve()
        #expect(try await client.send(.wipeMobile, to: [wipe], approval: bound).outcomes.map(\.outcome) == [.sent])
        #expect(await refusal { _ = try await client.send(.wipeMobile, to: [wipe], approval: bound) }
                == "This confirmation was already used. Confirm the command again to send it. Nothing was sent.")
        #expect(server.requests.count == 1)
    }

    @Test func theLostModeFlagIsReadAndTheLocationNever() throws {
        let json = #"{"mobileDeviceId":"7","security":{"lostModeEnabled":true,"lostModeMessage":"m","lostModeLocation":{"latitude":1.5}}}"#
        let device = try JSONDecoder().decode(JamfPro.MobileDevice.self, from: Data(json.utf8))
        #expect(device.security?.lostModeEnabled == true)
        // the log masks the message and the location whole
        let redacted = Redaction.body(Data(json.utf8)) ?? ""
        #expect(!redacted.contains("latitude") && !redacted.contains("\"m\""))
    }
}
