import Foundation
import Testing
import JTKit
@testable import JTKit

// Review of 27 December 2026 (2.3.0), the software update rules. Made-up devices and dates.

@Suite("2.3.0: only the Blueprint’s current deadline counts")
struct CurrentDeadlineOnlyTests {
    typealias Step = EarlierStepAndInstallTests

    // Apple posted 26.7.3 on 9 Nov: the update started then. 26.7.2 was due 9 Nov 22:59 UTC,
    // 26.7.3 is due 23 Nov 23:59 (the Mac’s local time).
    static let before = Step.status(state: "prepared", time: "2026-11-08T08:00:00")
    static let after = Step.status(state: "prepared", time: "2026-11-09T23:00:00")

    static func device(_ status: JamfPro.SoftwareUpdateStatus, now: String) -> DeviceStatus {
        Sample.classify(Step.member, status, target: Step.target(status, now: now), now: now)
    }

    @Test("A device that reported the older version before the newer one was posted: never past the older deadline")
    func reportedBefore() {
        let device = Self.device(Self.before, now: "2026-11-12T09:00:00")
        #expect(device.targetVersion == "26.7.3" && device.pastDeadline == false)
        #expect(device.earlierStepVersion == nil && device.earlierStepLapsed == nil)
    }

    @Test("A device that reported it after the newer one was posted: not past the deadline either; its detail names the missed one")
    func reportedAfter() throws {
        let now = "2026-11-12T09:00:00"
        let device = Self.device(Self.after, now: now)
        #expect(device.targetVersion == "26.7.3" && device.deadlineLocal == "2026-11-23T23:59:00")
        #expect(device.pastDeadline == false)
        #expect(!device.pastDeadlineByGrace(now: Sample.date(now)))
        // what the detail shows: which step, its deadline, and that it was missed
        #expect(device.earlierStepVersion == "26.7.2" && device.earlierStepLapsed == true)
        #expect(device.earlierStepDeadline == Sample.date("2026-11-09T22:59:11"))
        #expect(device.diagnosis == "26.7.2 downloaded but not installed after its deadline")
        #expect(device.needsAttention)
        let result = InspectFindings.evaluate(
            InspectInput(member: Step.member, status: Self.after, device: device, platformDeviceID: "P-1", reports: []),
            context: InspectContext(blueprintID: "6a2f0000-1111-4000-8000-00000000c0de", target: nil, since: nil,
                                    now: Sample.date(now), serverTimeZone: Sample.utc))
        let missed = try #require(result.findings.first { $0.cause == "Earlier step past its deadline" })
        #expect(missed.detail.contains("macOS 26.7.2, an earlier step of this Blueprint, wasn’t installed by its deadline"))
        #expect(missed.detail.contains("26.7.3 follows"))
        // not “stuck after its deadline”: the deadline that counts hasn’t passed
        #expect(!result.findings.contains { $0.cause == "Update stuck" })
        let downloaded = try #require(result.findings.first { $0.cause == "Update downloaded" })
        #expect(downloaded.detail.contains("wasn’t installed by its own deadline"))
    }

    @Test("Both count as past the deadline once the current one has passed")
    func currentDeadlinePassed() {
        for status in [Self.before, Self.after] {
            #expect(Self.device(status, now: "2026-11-25T12:00:00").pastDeadline == true)
        }
    }

    @Test("The deadline table lists both at the current target’s deadline, never at the earlier step’s")
    func deadlineTable() {
        let now = "2026-11-12T09:00:00"
        var first = Self.device(Self.before, now: now)
        first.jamfID = "1"
        var second = Self.device(Self.after, now: now)
        second.jamfID = "2"
        let zones = DeadlineZones.zones(devices: [first, second], here: Sample.utc, now: Sample.date(now))
        #expect(zones.count == 1 && zones.first?.deviceCount == 2)
        #expect(zones.first?.deadline == Sample.date("2026-11-23T23:59:00"))
        #expect(zones.first?.target?.contains("earlier step") != true)
    }
}

@Suite("2.3.0: a long install is 16 hours for a Mac, 4 for an iPhone or iPad")
struct LongInstallLimitTests {
    static func installing(os: String, pending: String) -> JamfPro.SoftwareUpdateStatus {
        Sample.status([("device.operating-system.version", os), ("softwareupdate.install-state", "installing"),
                       ("softwareupdate.pending-version.os-version", pending)], time: "2026-11-04T23:00:00")
    }

    static func classify(_ member: JamfPro.GroupMember, _ status: JamfPro.SoftwareUpdateStatus, now: String) -> DeviceStatus {
        Classifier.classify(DeviceInput(member: member, status: status),
                            context: ClassificationContext(target: OSVersion("27.0.2"), serverTimeZone: Sample.utc, now: Sample.date(now)))
    }

    @Test("The limits, and the grace after a deadline stays 4 hours")
    func limits() {
        #expect(TargetRules.longInstall(isComputer: true) == 16 * 3_600)
        #expect(TargetRules.longInstall(isComputer: false) == 4 * 3_600)
        #expect(TargetRules.installGrace == 4 * 3_600)
    }

    @Test("A Mac that started at night and checked in the next morning: installing, not flagged, until 16 hours")
    func mac() throws {
        // started 23:00, checked in at 10:00 the next morning (Sample.mac's last contact)
        let status = Self.installing(os: "27.0.1", pending: "27.0.2")
        let morning = Self.classify(Sample.mac(), status, now: "2026-11-05T12:00:00")
        #expect(morning.diagnosis == "Installing now" && !morning.needsAttention)
        let atLimit = Self.classify(Sample.mac(), status, now: "2026-11-05T15:00:00")
        #expect(atLimit.diagnosis == "Installing now")
        let late = Self.classify(Sample.mac(), status, now: "2026-11-05T15:01:00")
        #expect(late.diagnosis == "Installing 27.0.2 for more than 16 hours; the device checks in but hasn’t reported a new status")
        #expect(late.needsAttention)
        // Inspect names the same number
        func inspect(now: String) -> InspectResult {
            InspectFindings.evaluate(
                InspectInput(member: Sample.mac(), status: status, device: Self.classify(Sample.mac(), status, now: now),
                             platformDeviceID: "P-1", reports: []),
                context: InspectContext(blueprintID: "6a2f0000-1111-4000-8000-00000000c0de", target: nil, since: nil,
                                        now: Sample.date(now), serverTimeZone: Sample.utc))
        }
        #expect(inspect(now: "2026-11-05T15:01:00").findings.contains { $0.cause == "Installing for more than 16 hours" })
        #expect(!inspect(now: "2026-11-05T12:00:00").findings.contains { $0.cause.hasPrefix("Installing for more than") })
    }

    @Test("An iPad the same night: flagged after 4 hours, as before")
    func iPad() {
        let status = Self.installing(os: "27.0.1", pending: "27.0.2")
        let iPad = Sample.iPad(os: "27.0.1")
        #expect(Self.classify(iPad, status, now: "2026-11-05T02:59:00").diagnosis == "Installing now")
        #expect(Self.classify(iPad, status, now: "2026-11-05T12:00:00").diagnosis
                == "Installing 27.0.2 for more than 4 hours; the device checks in but hasn’t reported a new status")
    }
}

@Suite("2.3.0: plain diagnoses")
struct PlainDiagnosisTests {
    static let started = Sample.date("2026-12-21T22:59:00")

    static func context() -> ClassificationContext {
        ClassificationContext(target: OSVersion("27.3.1"), since: started, serverTimeZone: Sample.utc,
                              now: Sample.date("2026-12-22T06:28:00"))
    }

    static func failed(_ reason: String, os: String = "27.2.1") -> DeviceStatus {
        let status = Sample.status([("device.operating-system.version", os), ("softwareupdate.install-state", "failed"),
                                    ("softwareupdate.failure-reason.count", "1"),
                                    ("softwareupdate.failure-reason.reason", reason),
                                    ("softwareupdate.failure-reason.timestamp", "2026-12-22T01:10:00")], time: "2026-12-22T01:10:00")
        return Classifier.classify(DeviceInput(member: Sample.iPad(os: os, lastContact: Sample.date("2026-12-22T01:10:00")),
                                               status: status), context: context())
    }

    @Test("Contact after the update started, no status report since: it checks in; without contact since: it may be switched off")
    func checksIn() {
        let old = Sample.status([("device.operating-system.version", "27.2.1")], time: "2026-12-19T08:00:00")
        // checked in on 22 Dec 02:15, after the update started on 21 Dec 22:59
        let checksIn = Classifier.classify(DeviceInput(member: Sample.iPad(os: "27.2.1", lastContact: Sample.date("2026-12-22T02:15:00")),
                                                       status: old), context: Self.context())
        #expect(checksIn.category == .noActivity)
        #expect(checksIn.diagnosis == "Checks in, but hasn’t sent a status report since the update started")
        // exactly at the start counts as after it
        let atStart = Classifier.classify(DeviceInput(member: Sample.iPad(os: "27.2.1", lastContact: Self.started), status: old),
                                          context: Self.context())
        #expect(atStart.diagnosis == "Checks in, but hasn’t sent a status report since the update started")
        // last contact before the update started: as before
        let silent = Classifier.classify(DeviceInput(member: Sample.iPad(os: "27.2.1", lastContact: Sample.date("2026-12-21T20:00:00")),
                                                     status: old), context: Self.context())
        #expect(silent.category == .noActivity)
        #expect(silent.diagnosis == "No report since the update started (switched off or not synced yet)")
        // neither needs attention, as before
        #expect(!checksIn.needsAttention && !silent.needsAttention)
    }

    @Test("“No software updates found” reads as “No update found” does", arguments: [
        "No software updates found", "No software updates found.", #"Error Domain=SUError Code=2 "No software updates found""#,
    ])
    func noUpdatesFound(reason: String) {
        let device = Self.failed(reason)
        let same = Self.failed(#"Code=3 "(null)""#)
        #expect(same.diagnosis == "No update offered (check deferrals and compatibility)")
        #expect(device.diagnosis == same.diagnosis)
        #expect(device.category == .failed && device.needsAttention)
    }

    @Test("“Software update failed.” says that the device gave no details", arguments: ["Software update failed.", "Software update failed"])
    func updateFailed(reason: String) {
        let device = Self.failed(reason)
        #expect(device.diagnosis == "Update failed (the device gave no details)")
        #expect(device.category == .failed && device.needsAttention)
        // a reason that says more keeps its own text
        #expect(Self.failed("Software update failed. Not enough space").diagnosis == "Other error: Software update failed. Not enough space")
    }
}
