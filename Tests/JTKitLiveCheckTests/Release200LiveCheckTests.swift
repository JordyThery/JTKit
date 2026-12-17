import Foundation
import Testing
@testable import JTKitLiveCheck

// 2.0.0: computer and mobile device groups are numbered separately, so the
// ledger and the scope rule keep them apart. Made-up hosts; no network.

@Suite("2.0.0: computer and mobile device groups with the same ID")
struct GroupFamilyTests {
    private let host = "https://test-a.jamf.example"

    @Test func theTypeKeepsItsFamily() {
        #expect(LiveCheckPolicy.objectReference("/api/v2/computer-groups/static-groups/7").resource == "computer-groups/static-groups")
        #expect(LiveCheckPolicy.objectReference("/api/v2/mobile-device-groups/static-groups/7").resource == "mobile-device-groups/static-groups")
        #expect(LiveCheckPolicy.objectReference("/api/v3/computer-groups/smart-groups").resource == "computer-groups/smart-groups")
        #expect(LiveCheckPolicy.objectReference("/JSSResource/computergroups/id/7").resource == "computergroups")
    }

    @Test func aRunsComputerGroupDoesntOpenTheMobileGroupWithTheSameID() throws {
        let policy = makePolicy()
        try policy.ledger.add(created("test-a.jamf.example", "computer-groups/static-groups", "7", "\(prefix) – G"), testPrefixes: [prefix])
        #expect(policy.decide(request("DELETE", "\(host)/api/v2/computer-groups/static-groups/7")).kind == .delete)
        #expect(!policy.decide(request("DELETE", "\(host)/api/v2/mobile-device-groups/static-groups/7")).isAllowed)
        #expect(!policy.decide(request("PATCH", "\(host)/api/v2/mobile-device-groups/static-groups/7", json: ["name": "x"])).isAllowed)
    }

    @Test func aClassicScopeNeedsAGroupOfItsOwnFamily() throws {
        let policy = makePolicy()
        let target = "test-a.jamf.example"
        try policy.ledger.add(created(target, "osxconfigurationprofiles", "21", "\(prefix) – Profile"), testPrefixes: [prefix])
        try policy.ledger.add(created(target, "mobiledevicegroups", "5", "\(prefix) – iPads"), testPrefixes: [prefix])
        try policy.ledger.add(created(target, "computergroups", "6", "\(prefix) – Macs"), testPrefixes: [prefix])
        func scoped(_ inner: String) -> String { "<os_x_configuration_profile><scope>\(inner)</scope></os_x_configuration_profile>" }
        let profile = "\(host)/JSSResource/osxconfigurationprofiles/id/21"
        let wrongFamily = scoped("<computer_groups><computer_group><id>5</id></computer_group></computer_groups>")
        #expect(!policy.decide(request("PUT", profile, body: wrongFamily)).isAllowed)
        let ownFamily = scoped("<computer_groups><computer_group><id>6</id></computer_group></computer_groups>")
        #expect(policy.decide(request("PUT", profile, body: ownFamily)).kind == .change)
    }

    @Test func moreJSONGroupKeysAreChecked() throws {
        let policy = makePolicy()
        let target = "test-a.jamf.example"
        try policy.ledger.add(created(target, "categories", "3", "\(prefix) – C"), testPrefixes: [prefix])
        let url = "\(host)/api/v1/categories/3"
        #expect(!policy.decide(request("PUT", url, json: ["name": "\(prefix) – C", "smartGroup": ["id": "1"]])).isAllowed)
        #expect(!policy.decide(request("PUT", url, json: ["name": "\(prefix) – C", "groupId": "1"])).isAllowed)
        #expect(policy.decide(request("PUT", url, json: ["name": "\(prefix) – C"])).kind == .change)
    }
}
