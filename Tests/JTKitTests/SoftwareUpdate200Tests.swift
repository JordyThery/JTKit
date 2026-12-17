import Foundation
import Testing
@testable import JTKit

// 2.0.0: a device whose status read failed isn't measured, the update step
// is picked per device, and a device without a contact date isn't offline.

private typealias S = Sample

private func step(_ predicate: String?, _ version: String) -> JamfPlatform.SoftwareUpdateBlock {
    JamfPlatform.SoftwareUpdateBlock(stepIndex: 0, componentIndex: 0, activationPredicate: predicate,
                                     enforcement: .specific(targetOSVersion: version, targetLocalDateTime: nil, detailsURL: nil))
}

private typealias Reader = SoftwareUpdateRules.Reader

@Suite("2.0.0: software update rules")
struct SoftwareUpdate200Tests {
    @Test func aFailedReadIsNotMeasured() {
        let failed = Classifier.classify(DeviceInput(member: S.iPad(), status: nil, statusProblem: "HTTP 500", statusReadFailed: true),
                                         context: S.context())
        #expect(failed.category == .notRead)
        #expect(!failed.category.isMeasured)
        #expect(!StatusCategory.measured.contains(.notRead))
        #expect(failed.diagnosis == "Update status couldn’t be read: not measured (refresh again)")
        // on target by its inventory alone: still on target
        let onTarget = Classifier.classify(DeviceInput(member: S.iPad(os: "27.0.1"), status: nil, statusProblem: "HTTP 500",
                                                       statusReadFailed: true), context: S.context())
        #expect(onTarget.category == .onTarget)
        // no management ID isn't a failed read: no report, as before
        #expect(S.classify(S.iPad(), nil, problem: "No management ID in Jamf Pro").category == .noReport)
        #expect(StatusCategory.notReadWarning(0) == nil)
        #expect(StatusCategory.notReadWarning(3) == "The update status of 3 devices couldn’t be read, so they aren’t measured. Refresh again.")
        #expect(StatusCategory.notReadWarning(1) == "The update status of 1 device couldn’t be read, so it isn’t measured. Refresh again.")
    }

    @Test func noContactDateIsntOffline() {
        // a fresh status report is a sign of life
        let reporting = S.classify(S.iPad(lastContact: nil), S.status([("device.operating-system.version", "26.7.1")]))
        #expect(reporting.category != .offline)
        // an old one, without a contact date, is offline
        let old = S.classify(S.iPad(lastContact: nil), S.status([("device.operating-system.version", "26.7.1")], time: "2026-08-01T00:00:00"))
        #expect(old.category == .offline)
    }

    @Test func anotherFamilysStepIsNeverUsed() {
        let iPadOnly = [step("@status(device.operating-system.family) == 'iPadOS'", "27.1")]
        #expect(Reader.block(for: "macOS", in: iPadOnly) == nil)
        #expect(Reader.block(for: "iPadOS", in: iPadOnly) == iPadOnly[0])
        let excluding = [step("@status(device.operating-system.family) != 'iPadOS'", "27.0")]
        #expect(Reader.block(for: "macOS", in: excluding) == excluding[0])
        #expect(Reader.block(for: "iPadOS", in: excluding) == nil)
        #expect(Reader.block(for: "macOS", in: [step(nil, "27.2")])?.activationPredicate == nil)
    }

    @Test func theStepIsPickedByVersion() {
        let steps = [step("@status(device.operating-system.family) == 'iPadOS' AND @status(device.operating-system.version) BEGINSWITH '26'", "26.7.3"),
                     step("@status(device.operating-system.family) == 'iPadOS' AND @status(device.operating-system.version) >= '27.0'", "27.2")]
        #expect(Reader.block(for: "iPadOS", os: "26.7.1", in: steps) == steps[0])
        #expect(Reader.block(for: "iPadOS", os: "27.0.1", in: steps) == steps[1])
        // on neither: no step applies
        #expect(Reader.block(for: "iPadOS", os: "18.6", in: steps) == nil)
        #expect(Reader.stepWarnings(steps, osNames: ["iPadOS"]).isEmpty)
        // an OR isn't read: kept
        let either = [step("@status(device.operating-system.version) BEGINSWITH '26' OR @status(device.operating-system.version) BEGINSWITH '18'", "26.7.3")]
        #expect(Reader.block(for: "iPadOS", os: "18.6", in: either) == either[0])
    }

    @Test func severalStepsForTheSameDevicesAreNamed() {
        let steps = [step("@status(device.operating-system.family) == 'macOS'", "27.1"),
                     step("@status(device.operating-system.family) == 'macOS'", "27.2")]
        #expect(Reader.stepWarnings(steps, osNames: ["macOS", "iPadOS"])
                == ["The Blueprint has 2 software updates for macOS that apply to the same devices; each device is measured against the first one."])
    }
}
