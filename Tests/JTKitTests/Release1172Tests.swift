import Foundation
import Testing
@testable import JTKit
import JTKitTestSupport

// 1.17.2: a Mac in Apple's built-in device management is a Mac (Apple names
// the family PRODUCT_FAMILY_MAC there), a server error for a device's details
// is answered at once instead of after three waits, and a command Apple
// rejects without a reason gets one line. Made-up serials; no real network.

/// Apple's answer while a Mac is locked or being erased: a web page, HTTP 500.
private let lockedMacPage = MockResponse(
    status: 500, headers: ["Content-Type": "text/html"],
    body: Data("<html><head><title>500 Internal Server Error</title></head><body><center><h1>500 Internal Server Error</h1></center></body></html>".utf8))

private let detailsJSON = #"{"data":{"type":"mdmDeviceDetails","id":"ZZTESTMAC001","attributes":{"deviceLockStatus":"UNLOCKED","isSupervised":true}}}"#

@MainActor
@Suite("1.17.2: Apple's built-in device management")
struct Release1172Tests {
    @Test("Apple's documented family names: only Macs are Macs", arguments: [
        ("PRODUCT_FAMILY_MAC", true), ("product_family_mac", true), ("Mac", true), ("MAC", true),
        ("PRODUCT_FAMILY_IPHONE", false), ("PRODUCT_FAMILY_IPAD", false), ("PRODUCT_FAMILY_VISION", false),
        ("PRODUCT_FAMILY_UNKNOWN", false), ("", false),
    ])
    func family(name: String, isMac: Bool) {
        #expect(ABM.ManagedDevice(id: "1", serialNumber: "ZZTESTMAC001", productFamily: name).isMac == isMac)
    }

    @Test func noFamilyIsNoMac() {
        #expect(!ABM.ManagedDevice(id: "1", serialNumber: "ZZTESTMAC001").isMac)
    }

    @Test("Apple's own example list: its Macs read as Macs")
    func appleExampleList() async throws {
        let rig = AppleRig(Apple.server { request in
            request.path == "/v1/mdmDevices" ? .json(200, #"""
                {"data":[{"type":"mdmDevices","id":"ZZTESTMAC001","attributes":{"serialNumber":"ZZTESTMAC001","deviceName":"MacBook Pro","productFamily":"PRODUCT_FAMILY_MAC","model":"Mac15,6","deviceCapacity":"512GB"}},
                         {"type":"mdmDevices","id":"ZZTESTPAD001","attributes":{"serialNumber":"ZZTESTPAD001","deviceName":"iPad","productFamily":"PRODUCT_FAMILY_IPAD"}}],
                 "links":{"self":"x"},"meta":{"paging":{"total":2}}}
                """#) : nil
        })
        let devices = try await rig.client.appleManagedDevices()
        #expect(devices["ZZTESTMAC001"]?.isMac == true)
        #expect(devices["ZZTESTPAD001"]?.isMac == false)
    }

    @Test("A server error for a device's details is answered once, at once", arguments: [500, 503])
    func detailsServerError(status: Int) async throws {
        let rig = AppleRig(Apple.server { request in
            request.path == "/v1/mdmDevices/ZZTESTMAC001/details"
                ? (status == 500 ? lockedMacPage : Apple.error(status)) : nil
        })
        await #expect(throws: ABM.ManagedDetailsUnavailable(status: status)) {
            try await rig.client.appleManagedDeviceDetails(id: "ZZTESTMAC001")
        }
        #expect(rig.api.filter { $0.path.hasSuffix("/details") }.count == 1)
        #expect(rig.time.waits.isEmpty)
    }

    @Test("Details: an answer as before; 404 is a device that's gone")
    func detailsAnswers() async throws {
        let rig = AppleRig(Apple.server { request in
            request.path == "/v1/mdmDevices/ZZTESTMAC001/details" ? .json(200, detailsJSON) : nil
        })
        let detail = try #require(try await rig.client.appleManagedDeviceDetails(id: "ZZTESTMAC001"))
        #expect(detail.isLocked == false && detail.isSupervised == true)
        #expect(try await rig.client.appleManagedDeviceDetails(id: "GONE1") == nil)
    }

    @Test("A rejection without Apple's reason gets one line; Apple's reason is kept")
    func rejectionLines() {
        #expect(MDMCommand.Outcome.rejected(nil).line == ABM.unexplainedRejection)
        #expect(ABM.unexplainedRejection == "Apple Business didn’t accept it and gave no reason. This happens when a device has only just enrolled, or when a Mac is already locked or has a lock waiting.")
        #expect(MDMCommand.Outcome.rejected("Not managed.").line == "Apple Business didn’t accept it: Not managed.")
    }

    @Test("Wipe Computer through Apple Business says where the unlock PIN is; other wipes don't")
    func wipePIN() {
        let pin = "Apple Business creates a PIN to unlock the Mac after the erase: Devices › Inventory › this Mac, Overview."
        #expect(MDMCommand.wipeComputer.consequence(on: .appleBusiness)
                .hasPrefix("All data on the Mac will be erased, and Apple Business no longer manages it. This can’t be undone. \(pin)"),
                "1.17.3 adds a sentence after the PIN")
        #expect(!MDMCommand.wipeMobile.consequence(on: .appleBusiness).contains("PIN"))
        #expect(!MDMCommand.wipeComputer.consequence(on: .intune).contains("Apple Business"))
    }
}
