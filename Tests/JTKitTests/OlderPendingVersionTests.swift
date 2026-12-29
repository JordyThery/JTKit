import Foundation
import Testing
import JTKit
@testable import JTKit

/// A pending version older than the rule’s target, when it isn’t recognized as
/// this Blueprint’s earlier step: never the target, only shown (2.3.1).
/// Made-up devices.
@Suite("2.3.1: an older pending version is never the target")
struct OlderPendingVersionTests {
    // 26.7.4 and 27.3 posted 14 Dec, 26.7.5 and 27.3.1 posted 21 Dec
    static func postings(_ list: [(String, String, String)]) -> String {
        list.map { #"{"ProductVersion":"\#($0.0)","Build":"\#($0.1)","PostingDate":"\#($0.2)","SupportedDevices":["J314sAP"]}"# }.joined(separator: ",")
    }
    static let current = [("27.3.1", "26D61", "2026-12-21"), ("26.7.5", "25G361", "2026-12-21")]
    static let earlier = [("27.3", "26D50", "2026-12-14"), ("26.7.4", "25G350", "2026-12-14")]
    static let gdmf = #"{"PublicAssetSets":{"macOS":[\#(postings(current))]},"AssetSets":{"macOS":[\#(postings(current + earlier))]}}"#
    static func major(_ major: String, _ releases: [(String, String, String)]) -> String {
        let rows = releases.map { #"{"ProductVersion":"\#($0.0)","Build":"\#($0.1)","ReleaseDate":"\#($0.2)T00:00:00Z"}"# }
        return #"{"OSVersion":"\#(major)","Latest":\#(rows[0]),"SecurityReleases":[\#(rows.joined(separator: ","))]}"#
    }
    static let sofa = #"{"OSVersions":[\#(major("27", [current[0], earlier[0]])),\#(major("26", [current[1], earlier[1]]))],"#
        + #""Models":{"MacBookPro18,3":{"OSVersions":[27,26,15]}},"Devices":{"J314sAP":{"DeviceID":"MacBookPro18,3"}}}"#
    static let catalog = try! AppleReleases.Catalog(sofaMacOS: Data(sofa.utf8), gdmf: Data(gdmf.utf8))

    static let minor = TargetRulesTests.block(.semantic(minorEnforceAfterDays: 10, deploymentTime: "23:59"))
    static let latest = TargetRulesTests.block(.latest(enforceAfterDays: 7, deploymentTime: "23:59"))
    static let now = "2026-12-29T12:02:00"

    static func status(os: String, pending: String, deadline: String, state: String, updated: String) -> JamfPro.SoftwareUpdateStatus {
        Sample.status([("device.operating-system.version", os), ("softwareupdate.device-id", "J314sAP"),
                       ("softwareupdate.install-state", state),
                       ("softwareupdate.pending-version.os-version", pending),
                       ("softwareupdate.pending-version.target-local-date-time", deadline),
                       ("softwareupdate.install-reason.reason", "declaration")], time: updated)
    }

    /// A Mac on 26.7.3 with 26.7.4 downloaded, due 28 Dec 22:59 UTC.
    static let downloaded = status(os: "26.7.3", pending: "26.7.4", deadline: "2026-12-28 22:59:10 +0000", state: "prepared",
                                   updated: "2026-12-29T06:55:58")
    /// A Mac on 15.7.1 downloading 27.3, due 21 Dec 22:59 UTC.
    static let downloading = status(os: "15.7.1", pending: "27.3", deadline: "2026-12-21 22:59:06 +0000", state: "downloading",
                                    updated: "2026-12-21T22:59:24")

    static func target(_ status: JamfPro.SoftwareUpdateStatus, os: String, block: JamfPlatform.SoftwareUpdateBlock,
                       reported: [String: Set<Int>] = [:], now: String = now) -> DeviceTarget {
        let known = PostingBasis(reportedMinutes: reported)
        let rule = TargetRules.target(os: os, model: "MacBookPro18,3", boardID: "J314sAP", osName: "macOS", context: .init(
            block: block, catalog: catalog, platform: .macOS, now: Sample.date(now), known: known))
        return TargetRules.fromDevice(
            rule, status: status, os: os, osName: "macOS", catalog: catalog, platform: .macOS, serverTimeZone: Sample.utc,
            model: "MacBookPro18,3", boardID: "J314sAP",
            earlierStepDeadline: { TargetRules.ruleDeadline(for: $0, block: block, catalog: catalog, platform: .macOS,
                                                            model: "MacBookPro18,3", boardID: "J314sAP", known: known) },
            earlierStepWindow: { TargetRules.ruleWindow(for: $0, block: block, catalog: catalog, platform: .macOS,
                                                        model: "MacBookPro18,3", boardID: "J314sAP", now: Sample.date(now), known: known) },
            known: known, now: Sample.date(now))
    }

    static func device(_ status: JamfPro.SoftwareUpdateStatus, os: String, target: DeviceTarget, now: String = now) -> DeviceStatus {
        Classifier.classify(DeviceInput(member: member(os), status: status), target: target,
                            context: ClassificationContext(target: nil, serverTimeZone: Sample.utc, now: Sample.date(now)))
    }

    static func member(_ os: String) -> JamfPro.GroupMember {
        var member = Sample.mac(os: os, model: "MacBookPro18,3")
        member.lastContact = Sample.date("2026-12-29T07:00:00")
        return member
    }

    static func findings(_ status: JamfPro.SoftwareUpdateStatus, os: String, _ device: DeviceStatus) -> [SoftwareUpdateRules.Finding] {
        InspectFindings.evaluate(
            InspectInput(member: member(os), status: status, device: device, platformDeviceID: "P-1", reports: []),
            context: InspectContext(blueprintID: "6a2f0000-1111-4000-8000-00000000c0de", target: nil, since: nil,
                                    now: Sample.date(now), serverTimeZone: Sample.utc)).findings
    }

    @Test("26.7.4 downloaded and due 28 Dec, the Blueprint asks for 26.7.5 by 31 Dec: not past the deadline")
    func notPastTheOlderDeadline() throws {
        let target = Self.target(Self.downloaded, os: "26.7.3", block: Self.minor)
        #expect(target.version == "26.7.5" && target.deadlineLocal == "2026-12-31T23:59:00" && !target.fromDevice)
        // shown with the deadline the device reports, and not said to be this Blueprint's
        #expect(target.earlierStepVersion == nil)
        #expect(target.olderPending == OlderPending(version: "26.7.4", deadline: Sample.date("2026-12-28T22:59:10"), lapsed: true))
        let device = Self.device(Self.downloaded, os: "26.7.3", target: target)
        #expect(device.targetVersion == "26.7.5" && device.pastDeadline == false && device.category == .otherUpdate)
        #expect(device.olderPending == target.olderPending && device.earlierStepVersion == nil)
        #expect(device.diagnosis == "26.7.4 downloaded but not installed after its deadline")
        #expect(device.targetFromDevice != true && device.targetDiffersFromRule != true)
        // Inspect says the same, without claiming the Blueprint sent it
        let findings = Self.findings(Self.downloaded, os: "26.7.3", device)
        let older = try #require(findings.first { $0.cause == "Older version past its deadline" })
        #expect(older.detail.contains("macOS 26.7.4 is pending and wasn’t installed by its deadline"))
        #expect(older.detail.contains("Jamf doesn’t report which declaration sent it. The Blueprint asks for 26.7.5"))
        #expect(!findings.contains { $0.cause == "Update stuck" || $0.cause.contains("arlier step") })
        #expect(!findings.contains { $0.detail.contains("of this Blueprint") })
        // the deadline table has it at 26.7.5's
        #expect(DeadlineZones.zones(devices: [device], now: Sample.date(Self.now)).map(\.target) == ["26.7.5"])
    }

    @Test("27.3 downloading and due 21 Dec, the Blueprint asks for 27.3.1 by 28 Dec: past the deadline of 27.3.1")
    func pastTheCurrentDeadline() throws {
        let target = Self.target(Self.downloading, os: "15.7.1", block: Self.latest)
        #expect(target.version == "27.3.1" && target.deadlineLocal == "2026-12-28T23:59:00" && target.deadlineDate == nil)
        #expect(target.olderPending?.version == "27.3" && target.olderPending?.deadline == Sample.date("2026-12-21T22:59:06"))
        let device = Self.device(Self.downloading, os: "15.7.1", target: target)
        #expect(device.targetVersion == "27.3.1" && device.pastDeadline == true && device.category == .otherUpdate)
        #expect(device.diagnosis == "Downloading (intermediate version 27.3)")
        // on 27 Dec 27.3's deadline had passed and 27.3.1's hadn't
        let before = "2026-12-27T12:00:00"
        let earlier = Self.device(Self.downloading, os: "15.7.1",
                                  target: Self.target(Self.downloading, os: "15.7.1", block: Self.latest, now: before), now: before)
        #expect(earlier.targetVersion == "27.3.1" && earlier.pastDeadline == false)
    }

    @Test("Not past its own deadline yet: Inspect says it is pending; a local date-time is kept as written")
    func beforeItsOwnDeadline() throws {
        let status = Self.status(os: "26.7.3", pending: "26.7.4", deadline: "2026-12-30T17:00:00", state: "downloading",
                                 updated: "2026-12-29T06:55:58")
        let target = Self.target(status, os: "26.7.3", block: Self.minor)
        #expect(target.version == "26.7.5")
        #expect(target.olderPending == OlderPending(version: "26.7.4", deadlineLocal: "2026-12-30T17:00:00"))
        let findings = Self.findings(status, os: "26.7.3", Self.device(status, os: "26.7.3", target: target))
        let older = try #require(findings.first { $0.cause == "Older version pending" })
        #expect(older.detail.hasPrefix("macOS 26.7.4 is pending, due "))
    }

    @Test("Recognized by a deadline the Blueprint’s devices reported: still its earlier step")
    func stillAnEarlierStep() {
        let key = PostingBasis.key(.macOS, OSVersion("26.7.4")!)
        let target = Self.target(Self.downloaded, os: "26.7.3", block: Self.minor,
                                 reported: [key: [PostingBasis.minute(Sample.date("2026-12-28T22:59:02"))]])
        #expect(target.version == "26.7.5" && target.earlierStepVersion == "26.7.4" && target.earlierStepLapsed)
        #expect(target.olderPending == nil)
    }

    @Test("A Blueprint that names a version is unchanged; a newer pending version is still what Jamf sent")
    func unchanged() {
        let named = TargetRulesTests.block(.specific(targetOSVersion: "26.7.5", targetLocalDateTime: "2026-12-31T17:00:00", detailsURL: nil))
        let lower = Self.target(Self.downloaded, os: "26.7.3", block: named)
        #expect(lower.version == "26.7.5" && lower.namedByBlueprint && lower.olderPending == nil && lower.earlierStepVersion == nil)
        let newer = Self.status(os: "26.7.3", pending: "27.3", deadline: "2026-12-28 22:59:10 +0000", state: "downloading",
                                updated: "2026-12-29T06:55:58")
        let sent = Self.target(newer, os: "26.7.3", block: Self.minor)
        #expect(sent.version == "27.3" && sent.fromDevice && sent.differsFromRule && sent.olderPending == nil)
    }

    @Test("Saved and read back; a history saved before 2.3.1 still reads")
    func codable() throws {
        let device = Self.device(Self.downloaded, os: "26.7.3", target: Self.target(Self.downloaded, os: "26.7.3", block: Self.minor))
        let data = try JSONEncoder().encode(device)
        #expect(try JSONDecoder().decode(DeviceStatus.self, from: data) == device)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["olderPending"] = nil
        let before = try JSONDecoder().decode(DeviceStatus.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(before.olderPending == nil && before.targetVersion == "26.7.5")
    }

    @Test("“Update failed due to low space.” says that the device has too little free space")
    func lowSpace() {
        func device(_ state: String) -> DeviceStatus {
            let status = Sample.status([("device.operating-system.version", "27.2"), ("softwareupdate.install-state", state),
                                        ("softwareupdate.pending-version.os-version", "27.3.1"),
                                        ("softwareupdate.failure-reason.count", "2"),
                                        ("softwareupdate.failure-reason.reason", "Update failed due to low space."),
                                        ("softwareupdate.failure-reason.timestamp", "2026-12-29T11:00:00")], time: "2026-12-29T11:00:00")
            return Classifier.classify(DeviceInput(member: Self.member("27.2"), status: status), context: ClassificationContext(
                target: OSVersion("27.3.1"), since: Sample.date("2026-12-21T00:00:00"), serverTimeZone: Sample.utc, now: Sample.date(Self.now)))
        }
        let failed = device("failed")
        #expect(failed.category == .failed && failed.needsAttention)
        #expect(failed.diagnosis == "Update failed: the device has too little free space")
        #expect(failed.error == "Update failed due to low space.")
        let prepared = device("prepared")
        #expect(prepared.diagnosis == "Downloaded, install blocked by too little free space on the device" && prepared.needsAttention)
    }
}

/// Jamf keeps a time per status item: a Mac that reschedules a missed install
/// rewrites its deadline and leaves its version as it was (2.3.1). Made-up devices.
@Suite("2.3.1: when a pending version’s deadline was reported")
struct PendingDeadlineTimeTests {
    typealias Memory = DeadlineMemoryTests

    /// 26.7.3 pending since 10 Nov, with `deadline` written at `time`.
    static func status(deadline: String, at time: String, extra: [JamfPro.StatusItem] = []) -> JamfPro.SoftwareUpdateStatus {
        let reported = "2026-11-10T08:00:00"
        return JamfPro.SoftwareUpdateStatus(items: [
            JamfPro.StatusItem(key: "device.operating-system.version", value: "26.7.2", lastUpdateTime: reported),
            JamfPro.StatusItem(key: "softwareupdate.device-id", value: "J314sAP", lastUpdateTime: reported),
            JamfPro.StatusItem(key: "softwareupdate.install-state", value: "prepared", lastUpdateTime: reported),
            JamfPro.StatusItem(key: "softwareupdate.install-reason.reason", value: "declaration", lastUpdateTime: reported),
            PendingVersionTimeTests.item(".os-version", "26.7.3", reported),
            PendingVersionTimeTests.item(".target-local-date-time", deadline, time),
        ] + extra)
    }

    @Test("A time written after the deadline is the next install attempt: the Mac stays past its deadline")
    func rescheduled() {
        let status = Self.status(deadline: "2026-11-24 10:17:00 +0000", at: "2026-11-24T06:00:00")
        let target = Memory.target(status)
        #expect(target.deadlineLocal == "2026-11-23T23:59:00")
        #expect(target.nextInstallAttempt == Sample.date("2026-11-24T10:17:00"))
        let device = Sample.classify(Sample.mac(os: "26.7.2", model: "MacBookPro18,3"), status, target: target, now: "2026-11-24T06:33:00")
        #expect(device.pastDeadline == true)
    }

    @Test("A deadline Jamf sent again after the deadline isn’t remembered as reported before it")
    func postingTime() {
        let status = Self.status(deadline: Memory.jamfDeadline, at: "2026-11-24T06:00:00")
        let found = TargetRules.reportedPosting(Memory.rule(), status: status, block: Memory.block, catalog: Memory.catalog,
                                                platform: .macOS, serverTimeZone: Sample.utc)
        #expect(found?.reportedAt == Sample.date("2026-11-24T06:00:00"))
    }

    @Test("Never earlier than the version’s own time, and a stray key doesn’t count")
    func times() {
        let stray = PendingVersionTimeTests.item(".softwareupdate.target-local-date-time", "2026-12-28T23:59:00", "2026-12-22T05:40:00")
        let earlier = Self.status(deadline: Memory.jamfDeadline, at: "2026-11-09T08:00:00", extra: [stray]).pendingVersion
        #expect(earlier?.updated == "2026-11-10T08:00:00" && earlier?.deadlineUpdated == "2026-11-10T08:00:00")
        let later = Self.status(deadline: Memory.jamfDeadline, at: "2026-11-12T08:00:00", extra: [stray]).pendingVersion
        #expect(later?.updated == "2026-11-10T08:00:00" && later?.deadlineUpdated == "2026-11-12T08:00:00")
    }
}
