import Foundation

extension SoftwareUpdateRules {
    /// One device as the classifier gets it: its inventory from the group’s
    /// membership, and its DDM status report.
    public nonisolated struct DeviceInput: Sendable, Hashable {
        public var member: JamfPro.GroupMember
        /// Nil when Jamf Pro has no report for it (404) or it couldn’t be read.
        public var status: JamfPro.SoftwareUpdateStatus?
        /// Why the report couldn’t be read (anything but “none yet”), e.g. a
        /// missing permission.
        public var statusProblem: String?
        /// The read of the report failed (2.0.0), as opposed to a device that
        /// can’t have one (no management ID): the device isn’t measured.
        public var statusReadFailed: Bool
        /// The Platform API’s device ID, found by serial number; nil when the
        /// serial isn’t in the Platform device list.
        public var platformDeviceID: String?

        public init(member: JamfPro.GroupMember, status: JamfPro.SoftwareUpdateStatus? = nil, statusProblem: String? = nil,
             platformDeviceID: String? = nil, statusReadFailed: Bool = false) {
            self.member = member
            self.status = status
            self.statusProblem = statusProblem
            self.platformDeviceID = platformDeviceID
            self.statusReadFailed = statusReadFailed
        }
    }

    /// What classification needs besides the devices.
    public nonisolated struct ClassificationContext: Sendable {
        /// The version the Blueprint asks for; nil when unknown (then nothing is on target).
        public var target: OSVersion?
        /// When the update started (the Blueprint’s last change): status
        /// reports and errors before it don’t count. Nil: every report counts.
        public var since: Date?
        /// The zone Jamf Pro writes status item times in.
        public var serverTimeZone: TimeZone
        public var now: Date
        /// No contact for longer than this: offline.
        public var staleDays: Int
        /// Whether a device can run a major: true or false when Apple’s release
        /// data knows its model or board ID, nil when it doesn’t.
        public var supports: @Sendable (_ model: String?, _ boardID: String?, _ major: Int) -> Bool?
        /// Below this major, a device that hasn’t started is pointed at its
        /// hardware (the oldest major Apple still updates); nil: never.
        public var oldestMaintainedMajor: Int?
        /// No release applies to this device’s hardware at all (the target rules
        /// found none): it is unsupported, whatever it reports.
        public var noApplicableRelease = false
        /// The target’s build, when known (2.1.0): a device on a beta build of
        /// the target’s own version isn’t on target.
        public var targetBuild: String?

        public init(target: OSVersion?, since: Date? = nil, serverTimeZone: TimeZone = .gmt, now: Date = Date(), staleDays: Int = 30,
             supports: @escaping @Sendable (_ model: String?, _ boardID: String?, _ major: Int) -> Bool? = { _, _, _ in nil },
             oldestMaintainedMajor: Int? = nil) {
            self.target = target
            self.since = since
            self.serverTimeZone = serverTimeZone
            self.now = now
            self.staleDays = staleDays
            self.supports = supports
            self.oldestMaintainedMajor = oldestMaintainedMajor
        }

        /// The context Apple’s release data gives for a platform.
        public init(target: OSVersion?, since: Date?, serverTimeZone: TimeZone, now: Date, staleDays: Int = 30,
             catalog: AppleReleases.Catalog?, platform: AppleReleases.Platform) {
            self.init(target: target, since: since, serverTimeZone: serverTimeZone, now: now, staleDays: staleDays,
                      supports: { model, board, major in catalog?.supports(model: model, boardID: board, major: major, platform) },
                      // Apple updates the current major and the two before it
                      oldestMaintainedMajor: catalog.flatMap { $0.majors(platform).prefix(3).last })
        }
    }

    /// One classified device: a row of the device list, the CSV and the history.
    public nonisolated struct DeviceStatus: Sendable, Hashable, Identifiable, Codable {
        /// Jamf Pro’s number of the device, unique only within its kind (`id` adds the kind).
        public var jamfID: String
        public var isComputer: Bool
        public var name: String
        public var serial: String
        /// The marketing name, e.g. “iPad Air (5th generation)”.
        public var model: String
        /// The model identifier, or the board ID the status report names when
        /// the inventory has none.
        public var modelIdentifier: String
        public var inventoryOS: String?
        public var reportedOS: String?
        public var installState: String?
        public var pendingVersion: String?
        public var failureCount: Int?
        /// The failure reason, shortened.
        public var error: String
        public var errorTime: String?
        /// Whether the error is from after the update started; nil without one.
        public var errorSinceUpdate: Bool?
        public var passcodePresent: Bool?
        public var lastContact: Date?
        /// The newest software update or OS item of the status report.
        public var statusUpdated: Date?
        /// The device’s own time zone (mobile devices only).
        public var timeZone: String?
        public var managementID: String?
        public var category: StatusCategory
        public var diagnosis: String
        /// Why the status report couldn’t be read, if it couldn’t.
        public var statusProblem: String?
        /// The device’s own target and why (nil in history saved before targets per device).
        public var targetVersion: String?
        public var targetReason: String?
        /// Apple’s release date of the target, a day (shown without a time).
        public var targetReleased: Date?
        /// Reports and errors before this didn’t count.
        public var activityFrom: Date?
        /// The deadline in the device’s local time.
        public var deadlineLocal: String?
        public var pastDeadline: Bool?
        /// Measured against the newest release its model can run: a newer major exists it can’t.
        public var limitedByHardware: Bool?
        /// The target is the version the device reports pending from a declaration.
        public var targetFromDevice: Bool?
        /// Then: what the Blueprint’s rule gives, and whether it differs.
        public var ruleTarget: String?
        public var ruleReason: String?
        public var targetDiffersFromRule: Bool?
        /// The deadline as a moment and its offset from UTC, when the device reported one.
        public var deadlineDate: Date?
        public var deadlineOffset: Int?
        /// Where the target comes from, e.g. “27.2, sent by Jamf, matches the Blueprint’s rule”.
        public var targetSource: String?
        /// Where the deadline comes from, e.g. “from Apple’s posting date”.
        public var deadlineSource: String?
        /// A deadline the device reported before the Blueprint’s last change
        /// (or Apple’s posting of the version): shown, not used. A moment, or
        /// the device’s local date-time when the report gave no offset.
        public var staleReportedDeadline: Date?
        public var staleReportedLocal: String?
        public var staleSince: Date?
        public var staleReason: StaleReason?
        /// `softwareupdate.device-id` from the status report.
        public var boardID: String?
        /// A Mac’s bootstrap token in Jamf Pro: `ESCROWED`, `NOT_ESCROWED`, `NOT_SUPPORTED`.
        public var bootstrapToken: String?
        /// This Blueprint’s earlier step, still pending: shown, not counted (`DeviceTarget`).
        public var earlierStepVersion: String?
        public var earlierStepDeadline: Date?
        public var earlierStepLocal: String?
        /// The step’s own deadline has passed: shown in the device’s detail.
        /// It never makes the device past the deadline (`pastDeadline` is the
        /// Blueprint’s current deadline only).
        public var earlierStepLapsed: Bool?
        /// The target pending with the deadline of this Blueprint’s earlier step: shown, not counted (`DeviceTarget`).
        public var carriedStepVersion: String?
        public var carriedDeadline: Date?
        public var carriedDeadlineLocal: String?
        /// The device’s next install attempt after a missed deadline: shown, not counted (`DeviceTarget`).
        public var nextInstallAttempt: Date?
        public var nextInstallAttemptLocal: String?
        /// A Rapid Security Response the device runs (`(a)`), and its build.
        public var rapidSecurityResponse: String?
        public var supplementalBuild: String?
        /// The beta program the device is enrolled in, if any.
        public var betaEnrollment: String?
        /// Why the pending update was started: `declaration`, `mdm`, …, comma-separated.
        public var installReason: String?
        /// A Mac’s FileVault as Jamf Pro reports its boot volume: `ENCRYPTED`, `UNENCRYPTED`, …
        public var fileVault: String?
        /// Battery health from the status report, else the inventory.
        public var batteryHealth: String?
        /// The Blueprint’s version ranges for this hardware, none of which
        /// covers the version the device runs (“macOS 27.0 to 27.0.1”).
        public var notCoveredBy: String?
        /// One of the Blueprint’s current declarations covers its version, but
        /// the device hasn’t fetched it; its own report is from `notFetchedSince`.
        public var notFetched: Bool?
        public var notFetchedSince: Date?
        /// The refresh measured the device against the Blueprint’s current
        /// declarations (Blueprint health could be read).
        public var declarationsChecked: Bool?
        /// Readiness (`ReadinessCheck`): from the inventory, and whether Jamf Pro
        /// has no status report of the device at all.
        public var supervised: Bool?
        public var ddmEnabled: Bool?
        public var neverReported: Bool?
        /// An iPhone or iPad enrolled with User Enrollment (Jamf Pro’s inventory).
        public var userEnrollment: Bool?
        /// The Jamf Pro site the device is in; nil for none, or in a history saved before 1.11.0.
        public var siteName: String?
        /// A version older than the target, pending from a declaration that isn’t known to be
        /// this Blueprint’s: shown, not counted (`DeviceTarget`); nil in a history saved before 2.3.1.
        public var olderPending: OlderPending?

        /// The device by kind and number: a Mac and an iPad can share a number.
        public var id: String { "\(isComputer ? "computer" : "mobileDevice")/\(jamfID)" }

        public enum CodingKeys: String, CodingKey {
            case jamfID = "id"
            case isComputer
            case name
            case serial
            case model
            case modelIdentifier
            case inventoryOS
            case reportedOS
            case installState
            case pendingVersion
            case failureCount
            case error
            case errorTime
            case errorSinceUpdate
            case passcodePresent
            case lastContact
            case statusUpdated
            case timeZone
            case managementID
            case category
            case diagnosis
            case statusProblem
            case targetVersion
            case targetReason
            case targetReleased
            case activityFrom
            case deadlineLocal
            case pastDeadline
            case limitedByHardware
            case targetFromDevice
            case ruleTarget
            case ruleReason
            case targetDiffersFromRule
            case deadlineDate
            case deadlineOffset
            case targetSource
            case deadlineSource
            case staleReportedDeadline
            case staleReportedLocal
            case staleSince
            case staleReason
            case boardID
            case bootstrapToken
            case earlierStepVersion
            case earlierStepDeadline
            case earlierStepLocal
            case earlierStepLapsed
            case carriedStepVersion
            case carriedDeadline
            case carriedDeadlineLocal
            case nextInstallAttempt
            case nextInstallAttemptLocal
            case rapidSecurityResponse
            case supplementalBuild
            case betaEnrollment
            case installReason
            case fileVault
            case batteryHealth
            case notCoveredBy
            case notFetched
            case notFetchedSince
            case declarationsChecked
            case supervised
            case ddmEnabled
            case neverReported
            case userEnrollment
            case siteName
            case olderPending
        }

        /// The newer of the version the device reports and the one in its
        /// inventory: a device that installed may not have reported it yet.
        public var currentOS: String { Classifier.newer(reportedOS, inventoryOS) ?? "" }

        /// The deadline as a moment: reported, or the local deadline in the
        /// device’s zone (this Mac’s for a device without one, as Macs).
        var deadlineMoment: Date? {
            deadlineDate ?? TargetRules.deadlineDate(deadlineLocal, timeZone: timeZone ?? TimeZone.current.identifier)
        }

        /// Past the deadline by more than an install gets (`installGrace`): a
        /// downloaded update that still hasn’t installed is stuck. Without a
        /// moment to measure from, past is past. Only the deadline that
        /// counts (the Blueprint’s current one): a late earlier step doesn’t
        /// make the device past it.
        func pastDeadlineByGrace(now: Date) -> Bool {
            return pastDeadline == true && (deadlineMoment.map { now >= $0.addingTimeInterval(TargetRules.installGrace) } ?? true)
        }

        /// iPadOS, iOS or macOS.
        public var osName: String { Classifier.osName(isComputer: isComputer, modelIdentifier: modelIdentifier) }

        /// The diagnoses that need someone to look (summary, Inspect’s default selection).
        static let attentionPattern = "too old for update declarations|^Download declined|passcode has to be entered|^Downloaded.*not installed after|downloaded but not installed after|[Ii]nstall blocked|^Update failed|^Download problem|^No update offered|^Other error|^Online, update not started|^On [A-Za-z]+ [0-9]+: check|^Installing .*for more than|^Installing .*since .*no contact since|^Jamf’s update doesn’t cover|^Hasn’t fetched Jamf’s|^Update declaration (failed|invalid)|^Update files no longer available"

        public var needsAttention: Bool { diagnosis.range(of: Self.attentionPattern, options: .regularExpression) != nil }


        /// Every stored property, in order, with the same defaults as the memberwise initializer.
        public init(
            jamfID: String,
            isComputer: Bool,
            name: String,
            serial: String,
            model: String,
            modelIdentifier: String,
            inventoryOS: String? = nil,
            reportedOS: String? = nil,
            installState: String? = nil,
            pendingVersion: String? = nil,
            failureCount: Int? = nil,
            error: String,
            errorTime: String? = nil,
            errorSinceUpdate: Bool? = nil,
            passcodePresent: Bool? = nil,
            lastContact: Date? = nil,
            statusUpdated: Date? = nil,
            timeZone: String? = nil,
            managementID: String? = nil,
            category: StatusCategory,
            diagnosis: String,
            statusProblem: String? = nil,
            targetVersion: String? = nil,
            targetReason: String? = nil,
            targetReleased: Date? = nil,
            activityFrom: Date? = nil,
            deadlineLocal: String? = nil,
            pastDeadline: Bool? = nil,
            limitedByHardware: Bool? = nil,
            targetFromDevice: Bool? = nil,
            ruleTarget: String? = nil,
            ruleReason: String? = nil,
            targetDiffersFromRule: Bool? = nil,
            deadlineDate: Date? = nil,
            deadlineOffset: Int? = nil,
            targetSource: String? = nil,
            deadlineSource: String? = nil,
            staleReportedDeadline: Date? = nil,
            staleReportedLocal: String? = nil,
            staleSince: Date? = nil,
            staleReason: StaleReason? = nil,
            boardID: String? = nil,
            bootstrapToken: String? = nil,
            earlierStepVersion: String? = nil,
            earlierStepDeadline: Date? = nil,
            earlierStepLocal: String? = nil,
            earlierStepLapsed: Bool? = nil,
            carriedStepVersion: String? = nil,
            carriedDeadline: Date? = nil,
            carriedDeadlineLocal: String? = nil,
            nextInstallAttempt: Date? = nil,
            nextInstallAttemptLocal: String? = nil,
            rapidSecurityResponse: String? = nil,
            supplementalBuild: String? = nil,
            betaEnrollment: String? = nil,
            installReason: String? = nil,
            fileVault: String? = nil,
            batteryHealth: String? = nil,
            notCoveredBy: String? = nil,
            notFetched: Bool? = nil,
            notFetchedSince: Date? = nil,
            declarationsChecked: Bool? = nil,
            supervised: Bool? = nil,
            ddmEnabled: Bool? = nil,
            neverReported: Bool? = nil,
            userEnrollment: Bool? = nil,
            siteName: String? = nil,
            olderPending: OlderPending? = nil
        ) {
            self.jamfID = jamfID
            self.isComputer = isComputer
            self.name = name
            self.serial = serial
            self.model = model
            self.modelIdentifier = modelIdentifier
            self.inventoryOS = inventoryOS
            self.reportedOS = reportedOS
            self.installState = installState
            self.pendingVersion = pendingVersion
            self.failureCount = failureCount
            self.error = error
            self.errorTime = errorTime
            self.errorSinceUpdate = errorSinceUpdate
            self.passcodePresent = passcodePresent
            self.lastContact = lastContact
            self.statusUpdated = statusUpdated
            self.timeZone = timeZone
            self.managementID = managementID
            self.category = category
            self.diagnosis = diagnosis
            self.statusProblem = statusProblem
            self.targetVersion = targetVersion
            self.targetReason = targetReason
            self.targetReleased = targetReleased
            self.activityFrom = activityFrom
            self.deadlineLocal = deadlineLocal
            self.pastDeadline = pastDeadline
            self.limitedByHardware = limitedByHardware
            self.targetFromDevice = targetFromDevice
            self.ruleTarget = ruleTarget
            self.ruleReason = ruleReason
            self.targetDiffersFromRule = targetDiffersFromRule
            self.deadlineDate = deadlineDate
            self.deadlineOffset = deadlineOffset
            self.targetSource = targetSource
            self.deadlineSource = deadlineSource
            self.staleReportedDeadline = staleReportedDeadline
            self.staleReportedLocal = staleReportedLocal
            self.staleSince = staleSince
            self.staleReason = staleReason
            self.boardID = boardID
            self.bootstrapToken = bootstrapToken
            self.earlierStepVersion = earlierStepVersion
            self.earlierStepDeadline = earlierStepDeadline
            self.earlierStepLocal = earlierStepLocal
            self.earlierStepLapsed = earlierStepLapsed
            self.carriedStepVersion = carriedStepVersion
            self.carriedDeadline = carriedDeadline
            self.carriedDeadlineLocal = carriedDeadlineLocal
            self.nextInstallAttempt = nextInstallAttempt
            self.nextInstallAttemptLocal = nextInstallAttemptLocal
            self.rapidSecurityResponse = rapidSecurityResponse
            self.supplementalBuild = supplementalBuild
            self.betaEnrollment = betaEnrollment
            self.installReason = installReason
            self.fileVault = fileVault
            self.batteryHealth = batteryHealth
            self.notCoveredBy = notCoveredBy
            self.notFetched = notFetched
            self.notFetchedSince = notFetchedSince
            self.declarationsChecked = declarationsChecked
            self.supervised = supervised
            self.ddmEnabled = ddmEnabled
            self.neverReported = neverReported
            self.userEnrollment = userEnrollment
            self.siteName = siteName
            self.olderPending = olderPending
        }
    }

    /// Joins inventory and status reports, puts every device in a category
    /// against the target version and adds a plain-language diagnosis.
    ///
    /// Devices only send status items when something changes, so an item can be
    /// weeks old. Only software update activity and errors reported after the
    /// update started count.
    public nonisolated enum Classifier {
        public static func classify(_ inputs: [DeviceInput], context: ClassificationContext) -> [DeviceStatus] {
            inputs.map { classify($0, context: context) }
        }

        public static func classify(_ input: DeviceInput, context ctx: ClassificationContext) -> DeviceStatus {
            let member = input.member
            let status = input.status
            let target = ctx.target
            let ddmOS = status?.osVersion
            let pending = status?.pendingVersion?.osVersion
            // the newer of what the device reports and its inventory
            let osText = newer(ddmOS, member.osVersion) ?? ""
            let os = OSVersion(osText)
            // an install state for a version the device already runs is left over
            // from that install: not busy, not failed
            let pendingIsNewer = pending.flatMap(OSVersion.init).map { version in os.map { version > $0 } ?? true } ?? true
            // a beta (seed) build of the target’s own version (2.1.0): Jamf’s
            // declaration still installs the release build, so the device isn’t
            // on target yet, and its install state for that version counts
            let osBuild = (osText == ddmOS ? status?.osBuild : member.osBuild) ?? status?.osBuild ?? member.osBuild
            let runsSeedOfTarget = target.map { target in os == target } == true
                && Self.isSeedBuild(osBuild) && !Self.isSeedBuild(ctx.targetBuild)
            let state = (pendingIsNewer || runsSeedOfTarget) ? status?.installState : nil
            let failTime = status?.failure?.timestamp
            let failAt = failTime.flatMap { JamfPro.serverDate($0, timeZone: ctx.serverTimeZone) }
            let failedSince = failAt.map { at in ctx.since.map { at >= $0 } ?? true } ?? false
            let updated = status?.newestUpdate.flatMap { JamfPro.serverDate($0, timeZone: ctx.serverTimeZone) }
            let fresh = ctx.since.map { since in updated.map { $0 >= since } ?? false } ?? true
            let ours = pending.flatMap(OSVersion.init).map { version in target.map { !(version < $0) } ?? true } ?? true
            let modelID = member.modelIdentifier.flatMap { $0.isEmpty ? nil : $0 }
            let unsupportedHardware = target.map { ctx.supports(modelID ?? status?.modelIdentifier, status?.deviceID, $0.major) == false } ?? false
            let busy = state?.isBusy ?? false
            let isFailed = state == .failed
            let itemCount = status?.itemCount ?? 0
            // no contact date in Jamf Pro (2.0.0): the newest status report is
            // its last sign of life; with neither, it isn’t called offline
            let stale = (member.lastSeen ?? updated).map { ctx.now.timeIntervalSince($0) > Double(ctx.staleDays) * 86_400 } ?? false
            // installing for hours: with contact since, the device checks in
            // but sends no new status; without, it may be asleep
            // (16 hours for a Mac, 4 for an iPhone or iPad: `TargetRules.longInstall(isComputer:)`)
            let longInstall = TargetRules.longInstall(isComputer: member.kind == .computer)
            let installingLong = state == .installing && updated.map { ctx.now.timeIntervalSince($0) > longInstall } == true
            let contactSince = member.lastSeen.map { seen in
                updated.map { seen >= $0.addingTimeInterval(TargetRules.laterContact) } ?? false
            } ?? false

            let category: StatusCategory
            if let target, let os, !(os < target), !runsSeedOfTarget { category = .onTarget }
            // a failed read is no measurement (2.0.0): never No report or Offline
            else if input.statusReadFailed && status == nil { category = .notRead }
            else if itemCount == 0 && ddmOS == nil { category = stale ? .offline : .noReport }
            else if ctx.noApplicableRelease { category = .unsupported }
            else if unsupportedHardware, let os, let target, os.major < target.major { category = .unsupported }
            else if stale { category = .offline }
            else if !fresh { category = .noActivity }
            else if busy && !ours { category = .otherUpdate }
            else if busy { category = .inProgress }
            // update failures since the update started and nothing in progress: failed,
            // also for another version pending (a count of 0 is no failure)
            else if isFailed || (failedSince && status?.failure?.count != 0) { category = .failed }
            else { category = .notStarted }

            let error = shortError(status?.failure?.reason)
            let errorNow = failedSince ? error : ""
            // the reason as the device wrote it too: a short error can lose the words that tell
            let reasonNow = failedSince ? [status?.failure?.reason ?? "", errorNow].joined(separator: " ") : ""
            // “Update failed due to low space.”
            let lowSpace = matches(errorNow, "[Ll]ow (disk )?space")
            let blocker: String
            if matches(reasonNow, "Passcode|Keybag") { blocker = "the passcode (it has to be entered to install)" }
            else if matches(errorNow, "[Bb]attery") { blocker = "low battery (installs when charging)" }
            else if lowSpace { blocker = "too little free space on the device" }
            else if matches(errorNow, "MediaPlaying") { blocker = "media playing" }
            else if matches(errorNow, "NetworkRequired") { blocker = "no network" }
            else { blocker = "" }
            let via = category == .otherUpdate ? pending.map { " (intermediate version \($0))" } ?? "" : ""
            let osName = osName(isComputer: member.kind == .computer, modelIdentifier: modelID ?? "")

            // Jamf heard from the device after the update started (with no start: no such case)
            let seenSinceStart: Bool = {
                guard let start = ctx.since, let seen = member.lastSeen else { return false }
                return seen >= start
            }()

            let diagnosis: String
            switch true {
            case category == .onTarget: diagnosis = "On target"
            case category == .unsupported && target == nil:
                diagnosis = "No \(osName) release this hardware can run"
            case category == .unsupported:
                diagnosis = "Hardware can’t run \(osName) \(target?.major ?? 0) (stays on its last supported version)"
            case category == .notRead: diagnosis = "Update status couldn’t be read: not measured (refresh again)"
            case category == .offline: diagnosis = "Offline: no contact for more than \(ctx.staleDays) days"
            // contact with Jamf since the update started, but no status report: it isn't switched off
            case category == .noActivity && seenSinceStart:
                diagnosis = "Checks in, but hasn’t sent a status report since the update started"
            case category == .noActivity: diagnosis = "No report since the update started (switched off or not synced yet)"
            case category == .noReport && input.statusProblem != nil: diagnosis = "Update status couldn’t be read"
            case category == .noReport: diagnosis = "No update status available"
            case state == .installing && installingLong && contactSince:
                diagnosis = "Installing \(pending.map { "\($0) " } ?? "")for more than \(Int(longInstall / 3_600)) hours; "
                    + "the device checks in but hasn’t reported a new status"
            // no check-in since it reported installing: it may be switched off, or stuck installing
            case state == .installing && installingLong:
                diagnosis = "Installing\(via) since \(updated.map(InspectFindings.dayTime) ?? "the update started"), "
                    + "no contact since (switched off or stuck)"
            case state == .installing: diagnosis = "Installing now\(via)"
            case runsSeedOfTarget && state == nil && errorNow.isEmpty:
                diagnosis = "Runs a beta of \(osText) (build \(osBuild ?? "?")); the release\(ctx.targetBuild.map { " (build \($0))" } ?? "") isn’t installed yet"
            case state == .prepared && !blocker.isEmpty: diagnosis = "Downloaded\(via), install blocked by \(blocker)"
            case state == .prepared: diagnosis = "Downloaded\(via), installs at the deadline"
            case busy && blocker.hasPrefix("the passcode"): diagnosis = "Downloading\(via); the passcode has to be entered to install"
            case busy: diagnosis = "Downloading\(via)"
            case lowSpace: diagnosis = "Update failed: the device has too little free space"
            case !blocker.isEmpty: diagnosis = "Install blocked by \(blocker)"
            case isFailed && errorNow.isEmpty: diagnosis = "Update failed (no error details)"
            case matches(reasonNow, "[Cc]ellular") && matches(reasonNow, "[Dd]eclin|[Rr]efus|not allowed"):
                diagnosis = "Download declined over a cellular connection: the device needs Wi-Fi"
            // a Mac whose update needs its bootstrap token and couldn't get it (Help: Bootstrap Token Not Escrowed)
            case matches(errorNow, "[Bb]ootstrap ?[Tt]oken"):
                diagnosis = "Update failed: the Mac couldn’t get its bootstrap token (check that it’s escrowed in Jamf Pro)"
            // the update files the device was working with are gone from Apple's servers (no public Apple page)
            case matches(errorNow, "AssetReloadNotFound"):
                diagnosis = "Update files no longer available from Apple; check again after the device’s next check-in"
            case matches(errorNow, "extractor|catalog|[Dd]ownload|[Tt]imed ?[Oo]ut|XPC|digested|[Nn]etwork"):
                diagnosis = "Download problem (device retries)"
            case errorNow == "No update found" || matches(errorNow, "NoUpdateFound|no update found|[Nn]o software updates? found"):
                diagnosis = "No update offered (check deferrals and compatibility)"
            // the device's whole reason, which says nothing more than that it failed
            case matches(errorNow, "^Software update failed\\.?$"): diagnosis = "Update failed (the device gave no details)"
            case !errorNow.isEmpty: diagnosis = "Other error: \(errorNow)"
            case os != nil && ctx.oldestMaintainedMajor.map { os!.major < $0 } == true:
                diagnosis = "On \(osName) \(os!.major): check if the hardware supports a newer \(osName)"
            // an error from before the update started doesn't count, but is there
            default: diagnosis = error.isEmpty ? "Online, update not started (no error)"
                : "Online, update not started (no error since the update started)"
            }

            return DeviceStatus(
                jamfID: member.id, isComputer: member.kind == .computer, name: member.name ?? "", serial: member.serialNumber ?? "",
                model: member.model ?? "", modelIdentifier: modelID ?? status?.modelIdentifier ?? status?.deviceID ?? "",
                inventoryOS: member.osVersion, reportedOS: ddmOS, installState: state?.rawValue, pendingVersion: pending,
                failureCount: status?.failure?.count, error: error, errorTime: failTime,
                errorSinceUpdate: failTime == nil ? nil : failedSince, passcodePresent: status?.passcodePresent ?? member.passcodePresent,
                lastContact: member.lastSeen, statusUpdated: updated, timeZone: member.timeZone, managementID: member.managementID,
                category: category, diagnosis: diagnosis, statusProblem: input.statusProblem, boardID: status?.deviceID,
                bootstrapToken: member.bootstrapTokenEscrowedStatus,
                rapidSecurityResponse: status?.supplementalExtraVersion ?? member.osRapidSecurityResponse,
                supplementalBuild: status?.supplementalBuild ?? member.osSupplementalBuild,
                betaEnrollment: status?.betaEnrollment.flatMap(DeviceDetailText.betaProgram),
                installReason: status.flatMap { $0.installReasons.isEmpty ? nil : $0.installReasons.joined(separator: ", ") },
                fileVault: member.diskEncryption?.bootPartitionFileVault2State,
                batteryHealth: status?.batteryHealth ?? member.batteryHealth,
                supervised: member.supervised, ddmEnabled: member.ddmEnabled,
                // no report at all (none, or one without a single item); a report that couldn't be read isn't that
                neverReported: input.statusProblem == nil && (status.map { $0.itemCount == 0 && $0.osVersion == nil } ?? true),
                userEnrollment: member.kind == .mobileDevice ? member.isUserEnrollment : nil, siteName: member.siteName)
        }

        /// A build Apple ships as a beta: it ends in a lowercase letter
        /// (`25E5233c`). A Rapid Security Response’s build does too, but its
        /// version has an extra (`(a)`), so it is never the target’s version.
        static func isSeedBuild(_ build: String?) -> Bool {
            guard let last = build?.trimmingCharacters(in: .whitespaces).last else { return false }
            return last.isASCII && last.isLowercase
        }

        /// One device measured against its own target (`TargetRules`): its
        /// target, the start of its activity, and its deadline.
        public static func classify(_ input: DeviceInput, target: DeviceTarget, context base: ClassificationContext) -> DeviceStatus {
            var ctx = base
            ctx.target = target.osVersion
            ctx.since = target.activityFrom
            ctx.noApplicableRelease = target.noApplicableRelease
            ctx.targetBuild = target.build
            // the target rules already chose a release this hardware can run
            ctx.supports = { _, _, _ in nil }
            var status = classify(input, context: ctx)
            status.targetVersion = target.version
            status.targetReason = target.reason
            status.targetReleased = target.released
            status.targetSource = target.source
            status.deadlineSource = target.deadlineSource?.text
            status.staleReportedDeadline = target.staleReportedDeadline
            status.staleReportedLocal = target.staleReportedLocal
            status.staleSince = target.staleSince
            status.staleReason = target.staleReason
            status.earlierStepVersion = target.earlierStepVersion
            status.earlierStepDeadline = target.earlierStepDeadline
            status.earlierStepLocal = target.earlierStepLocal
            status.earlierStepLapsed = target.earlierStepLapsed ? true : nil
            status.olderPending = target.olderPending
            status.carriedStepVersion = target.carriedStepVersion
            status.carriedDeadline = target.carriedDeadline
            status.carriedDeadlineLocal = target.carriedDeadlineLocal
            status.nextInstallAttempt = target.nextInstallAttempt
            status.nextInstallAttemptLocal = target.nextInstallAttemptLocal
            if let step = target.earlierStepVersion, status.category == .otherUpdate,
               let range = status.diagnosis.range(of: " (intermediate version \(step))") {
                // the intermediate version is this Blueprint's own earlier step
                status.diagnosis.replaceSubrange(range, with: " \(step) first (an earlier step of this Blueprint"
                                                     + (target.earlierStepLapsed ? ", past its deadline)" : ")"))
                status.diagnosis = status.diagnosis.replacingOccurrences(of: "Installing now ", with: "Installing ")
            }
            if target.fromDevice {
                status.targetFromDevice = true
                status.ruleTarget = target.ruleVersion
                status.ruleReason = target.ruleReason
                status.targetDiffersFromRule = target.differsFromRule
            }
            if target.unknown != nil {
                // never measured against nothing: shown with its reason, left out of every count
                status.category = .targetUnknown
                status.diagnosis = "Target unknown: " + target.reason
                status.activityFrom = nil
                status.limitedByHardware = nil
                return status
            }
            status.activityFrom = target.activityFrom
            status.deadlineLocal = target.deadlineLocal
            status.deadlineDate = target.deadlineDate
            status.deadlineOffset = target.deadlineOffset
            // only the Blueprint's current deadline counts: once it asks for a newer version,
            // a missed deadline of an earlier step is shown (`earlierStepLapsed`), never counted
            status.pastDeadline = status.category == .onTarget ? false
                : target.deadlineDate.map { $0 <= base.now }
                    ?? TargetRules.isPastDeadline(target.deadlineLocal, timeZone: input.member.timeZone, now: base.now)
            // downloaded and past the deadline by more than an install takes:
            // it didn't install when it should have; just past it, it installs now
            if let step = target.earlierStepLapsed ? target.earlierStepVersion
                : target.olderPending.flatMap({ $0.lapsed ? $0.version : nil }), status.diagnosis.hasPrefix("Downloaded") {
                // this Blueprint's earlier step, or another older version, downloaded and left past its own deadline
                status.diagnosis = "\(step) downloaded but not installed after its deadline"
            } else if let step = target.carriedStepVersion, status.pastDeadline != true, status.diagnosis.hasPrefix("Downloaded"),
                      status.diagnosis.hasSuffix("installs at the deadline") {
                // it holds the earlier step's deadline, already passed: it may install before the Blueprint's
                status.diagnosis = "Downloaded, holds the deadline of the earlier step \(step)"
            } else if status.pastDeadline == true, status.diagnosis.hasPrefix("Downloaded"), status.diagnosis.hasSuffix("installs at the deadline") {
                status.diagnosis = status.diagnosis.replacingOccurrences(
                    of: "installs at the deadline",
                    with: status.pastDeadlineByGrace(now: base.now) ? "not installed after the deadline" : "installs now (the deadline has just passed)")
            }
            status.limitedByHardware = target.limitedByHardware
            // Apple's update declaration starts at iOS and iPadOS 17 and macOS 14: an older OS can't
            // receive it; when Apple's data gives the model a newer version, that is the diagnosis
            if [.notStarted, .noActivity].contains(status.category), let current = OSVersion(status.currentOS),
               ReadinessCheck.isTooOldForDeclarations(current, isComputer: status.isComputer),
               let goal = target.osVersion, current < goal {
                status.diagnosis = "\(status.osName) \(current) is too old for update declarations (Apple’s start at "
                    + (status.isComputer ? "macOS 14" : "iOS and iPadOS 17") + "): update it another way first"
            }
            return status
        }

        /// The newer of two versions; the one that reads when the other doesn’t.
        public static func newer(_ first: String?, _ second: String?) -> String? {
            switch (first.flatMap(OSVersion.init), second.flatMap(OSVersion.init)) {
            case let (one?, two?): return one < two ? second : first
            case (_?, nil): return first
            case (nil, _?): return second
            case (nil, nil): return first ?? second
            }
        }

        /// iPadOS for an iPad, iOS for an iPhone, macOS for a Mac.
        public static func osName(isComputer: Bool, modelIdentifier: String) -> String {
            if isComputer || modelIdentifier.hasPrefix("Mac") { return "macOS" }
            return modelIdentifier.hasPrefix("iPad") ? "iPadOS" : "iOS"
        }

        /// A failure reason, shortened: the last `Code=… "text"` part of an
        /// NSError description, without its asset or catalog download note;
        /// Apple’s `(null)` means no update was found.
        public static func shortError(_ reason: String?) -> String {
            guard let text = reason, !text.isEmpty else { return "" }
            var result = text
            let codes = text.matches(of: /Code=(-?[0-9]+) "([^"]*)"/)
            if let last = codes.last { result = String(last.output.2) }
            if let note = result.firstMatch(of: #/ \((Asset|Catalog) download for [^)]*\)/#) {
                result.removeSubrange(note.range)
            }
            return result == "(null)" ? "No update found" : result
        }

        static func matches(_ text: String, _ pattern: String) -> Bool {
            !text.isEmpty && text.range(of: pattern, options: .regularExpression) != nil
        }
    }
}

extension JamfPro.GroupMember {
    /// When Jamf Pro last heard from the device: its last contact or its
    /// last inventory update, whichever is newer. Jamf Pro has no last
    /// contact for some devices that do send inventory.
    public nonisolated var lastSeen: Date? {
        switch (lastContact, lastInventoryUpdate) {
        case let (contact?, inventory?): max(contact, inventory)
        case let (contact, inventory): contact ?? inventory
        }
    }
}
