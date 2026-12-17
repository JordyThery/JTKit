import Foundation
import Testing
@testable import JTKit

// 1.17.3: Lock Computer through Apple Business: where the unlock PIN is,
// what a locked Mac can't take, and supervised Macs only; a wiped Mac needs
// macOS installed again. Made-up serials.

@Suite("1.17.3: Lock Computer through Apple Business")
struct Release1173Tests {
    @Test func theConfirmationSaysWhereThePINIsAndWhatLockingMeans() {
        #expect(MDMCommand.lockComputer.consequence(on: .appleBusiness)
                == "The Mac locks the next time Apple Business reaches it. Apple Business creates a six-digit unlock PIN, shown only in Apple Business: Devices › Inventory › this Mac, Overview, “Device is locked”. While the Mac is locked it can’t be wiped: a Wipe waits until someone unlocks it with the PIN.")
        #expect(MDMCommand.appleLockPINNote == "The unlock PIN is in Apple Business, on this Mac’s page.")
        #expect(!MDMCommand.lockComputer.consequence(on: .jamfPro).contains("Apple Business"), "Jamf Pro's Lock is unchanged")
    }

    @Test func wipeComputerSaysMacOSHasToBeInstalledAgain() {
        #expect(MDMCommand.wipeComputer.consequence(on: .appleBusiness)
                == "All data on the Mac will be erased, and Apple Business no longer manages it. This can’t be undone. Apple Business creates a PIN to unlock the Mac after the erase: Devices › Inventory › this Mac, Overview. macOS then has to be installed again before the Mac can be set up.")
        #expect(!MDMCommand.wipeComputer.consequence(on: .jamfPro).contains("installed again"), "Jamf Pro's Wipe is unchanged")
        #expect(!MDMCommand.wipeMobile.consequence(on: .appleBusiness).contains("installed again"))
    }

    @Test func onlySupervisedMacsAreLockedThroughAppleBusiness() {
        #expect(MDMCommand.lockComputer.needsSupervision(on: .appleBusiness))
        #expect(!MDMCommand.lockComputer.needsSupervision(on: .jamfPro), "Jamf Pro locks any managed Mac")
        #expect(!MDMCommand.wipeComputer.needsSupervision(on: .appleBusiness))
        let targets: [MDMCommand.Target] = [
            .appleBusiness(serial: "ZZTESTMAC001", kind: .computer, supervised: true),
            .appleBusiness(serial: "ZZTESTMAC002", kind: .computer, supervised: false),
            .appleBusiness(serial: "ZZTESTMAC003", kind: .computer),
        ]
        let plan = MDMCommand.lockComputer.plan(for: targets, on: .appleBusiness)
        #expect(plan.receiving.map(\.serial) == ["ZZTESTMAC001", "ZZTESTMAC003"], "unknown supervision is sent; the Mac refuses it")
        #expect(plan.skipped.map(\.reason) == [.notSupervised])
    }
}
