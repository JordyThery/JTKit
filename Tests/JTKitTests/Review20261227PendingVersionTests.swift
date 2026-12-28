import Foundation
import Testing
import JTKit
@testable import JTKit

// Review of 27 December 2026 (2.3.0): the report time of a pending version. Made-up devices and dates.

@Suite("2.3.0: when a pending version was reported")
struct PendingVersionTimeTests {
    static func item(_ key: String, _ value: String, _ time: String) -> JamfPro.StatusItem {
        JamfPro.StatusItem(key: "softwareupdate.pending-version" + key, value: value, lastUpdateTime: time)
    }

    @Test("Its version keys give the time; a deadline or a stray key rewritten later doesn’t")
    func versionKeysOnly() {
        // 27.2.1 pending since 29 Nov; on 22 Dec the device rewrote a deadline under a stray key
        let status = JamfPro.SoftwareUpdateStatus(items: [
            Self.item(".os-version", "27.2.1", "2026-11-29T09:12:00"),
            Self.item(".build-version", "25C60", "2026-11-29T09:12:01"),
            Self.item(".target-local-date-time", "2026-12-06T23:59:00", "2026-11-30T08:00:00"),
            Self.item(".softwareupdate.target-local-date-time", "2026-12-28T23:59:00", "2026-12-22T05:40:00"),
        ])
        #expect(status.pendingVersion?.updated == "2026-11-29T09:12:01")
        #expect(status.pendingVersion?.targetLocalDateTime == "2026-12-06T23:59:00")
        // the report’s newest time still counts every software update item
        #expect(status.newestUpdate == "2026-12-22T05:40:00")
    }

    @Test("Jamf Pro’s single nested item gives the time too; only a deadline: no time")
    func nestedItem() {
        let nested = JamfPro.SoftwareUpdateStatus(items: [
            Self.item("", "{os-version=27.2.1, build-version=25C60}", "2026-11-29T09:12:00"),
            Self.item(".softwareupdate.target-local-date-time", "2026-12-28T23:59:00", "2026-12-22T05:40:00"),
        ])
        #expect(nested.pendingVersion?.osVersion == "27.2.1" && nested.pendingVersion?.updated == "2026-11-29T09:12:00")
        let deadlineOnly = JamfPro.SoftwareUpdateStatus(items: [
            Self.item(".target-local-date-time", "2026-12-06T23:59:00", "2026-11-30T08:00:00"),
        ])
        #expect(deadlineOnly.pendingVersion?.updated == nil)
    }

    @Test("So an old pending version isn’t taken as reported after the update started")
    func oldPendingVersionIsNoTarget() {
        typealias Step = EarlierStepAndInstallTests
        // 26.7.2 pending since 5 Nov (before 26.7.3 was posted on 9 Nov), a stray key rewritten on 10 Nov
        let status = JamfPro.SoftwareUpdateStatus(items: [
            JamfPro.StatusItem(key: "device.operating-system.version", value: "26.7.1", lastUpdateTime: "2026-11-05T08:00:00"),
            JamfPro.StatusItem(key: "softwareupdate.install-state", value: "prepared", lastUpdateTime: "2026-11-05T08:00:00"),
            JamfPro.StatusItem(key: "softwareupdate.install-reason.reason", value: "declaration", lastUpdateTime: "2026-11-05T08:00:00"),
            Self.item(".os-version", "26.7.2", "2026-11-05T08:00:00"),
            Self.item(".softwareupdate.target-local-date-time", "2026-11-09 22:59:11 +0000", "2026-11-10T07:00:00"),
        ])
        let target = Step.target(status, now: "2026-11-11T09:00:00")
        #expect(target.version == "26.7.3" && !target.fromDevice && target.earlierStepVersion == nil)
    }
}
