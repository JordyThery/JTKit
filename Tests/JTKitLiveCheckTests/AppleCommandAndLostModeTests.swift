import Foundation
import Testing
@testable import JTKitLiveCheck

// 1.17.0: Apple Business device commands and Lost Mode are never sent in a
// live check, on any tenant, also to a listed test device. Made-up tenants,
// IDs and serials only.

private let labDevice = "C02LABDEV01"

private func labPolicy() -> LiveCheckPolicy {
    let list = AllowList(version: 3, tenants: [
        .init(role: "lab", service: .jamfPro, host: "lab.jamf.example", access: .readOnly,
              testDevices: [.init(serial: labDevice)]),
        .init(role: "apple-business", service: .appleBusinessManager, clientID: "BUSINESSAPI.test", access: .readOnly),
    ])
    return LiveCheckPolicy(allowList: list, roles: nil, includeProduction: false, prefix: prefix,
                           ledger: Ledger(fileURL: tempFolder().appending(path: "ledger.json")), writesAllowed: true,
                           thisMacSerial: "C02THISMAC1")
}

private func refusal(_ decision: LiveDecision) -> String? {
    if case .refuse(let reason) = decision { return reason }
    return nil
}

@Suite("Live check: Apple Business commands and Lost Mode (1.17.0)")
struct AppleCommandAndLostModeTests {
    @Test func appleCommandExecutionsAreNeverRun() {
        let policy = labPolicy()
        policy.recordAppleToken("issued", clientID: "BUSINESSAPI.test")
        let auth = ["Authorization": "Bearer issued"]
        let send = policy.decide(request("POST", "https://api-business.apple.com/v1/mdmCommandExecutions", headers: auth,
                                         json: ["data": ["type": "mdmCommandExecutions"]]))
        #expect(refusal(send) == "Apple Business device commands are never run")
        let status = policy.decide(request("GET", "https://api-business.apple.com/v1/mdmCommandExecutions/ABC123", headers: auth))
        #expect(refusal(status) == "Apple Business device commands are never run")
        // ordinary reads stay allowed
        #expect(policy.decide(request("GET", "https://api-business.apple.com/v1/mdmDevices", headers: auth)).kind == .read)
    }

    @Test(arguments: [
        "https://lab.jamf.example/JSSResource/mobiledevicecommands/command/DisableLostMode/id/7",
        "https://lab.jamf.example/JSSResource/mobiledevicecommands/command/PlayLostModeSound/id/7",
        "https://lab.jamf.example/api/v1/devices/ABCD/lostmode",
    ])
    func lostModeByPathIsRefused(url: String) {
        #expect(refusal(labPolicy().decide(request("POST", url))) == "Lost Mode is never sent in a live check")
    }

    @Test func lostModeInTheBodyIsRefused() {
        let policy = labPolicy()
        let xml = "<mobile_device_command><general><command>EnableLostMode</command><lost_mode_message>m</lost_mode_message></general><mobile_devices><mobile_device><id>7</id></mobile_device></mobile_devices></mobile_device_command>"
        #expect(refusal(policy.decide(request("POST", "https://lab.jamf.example/JSSResource/mobiledevicecommands/command", body: xml)))
                == "Lost Mode is never sent in a live check")
        let modern = request("POST", "https://lab.jamf.example/api/v2/mdm/commands", json: [
            "clientData": [["managementId": "aaaa"]], "commandData": ["commandType": "ENABLE_LOST_MODE"]])
        #expect(refusal(policy.decide(modern)) == "Lost Mode is never sent in a live check")
    }

    @Test func readsMentioningLostModeStayReads() {
        // the inventory’s Lost Mode flag is read like any other field
        #expect(labPolicy().decide(request("GET", "https://lab.jamf.example/api/v2/mobile-devices/detail?section=SECURITY")).kind == .read)
    }
}
