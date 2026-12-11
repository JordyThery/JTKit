import Foundation

extension DemoSoftwareUpdate {
    /// One organization’s software update samples (1.16.0): its devices,
    /// groups, the two Blueprints and their rules, and its content caching
    /// samples. `contoso` is the set `DemoSoftwareUpdate`’s statics describe,
    /// unchanged; `contosoEurope` is a second, smaller one for an app that
    /// shows several organizations side by side, served by Demo Mode’s second
    /// Platform organization (`Connection.demoJamfPlatformEurope`).
    ///
    /// Contoso Europe has three iPads and four Macs (device numbers 301–303
    /// and 401–404, serials `ZZDEMOE…`): its iPad Blueprint asks for 27.0.2
    /// (another target than Contoso’s 27.1), and its Mac Blueprint has the
    /// same name as Contoso’s, “Contoso – Mac Update”, with minor updates
    /// 14 days after release at 17:00. No Loaner Macs, no spare iPads and no
    /// pilot devices.
    public struct Organization: Sendable, Hashable {
        /// e.g. "Contoso".
        public let name: String
        public let iPads: [Device]
        public let macs: [Device]
        /// Devices that were in the pilot groups of `pastRefreshes` only (see `DemoSoftwareUpdate.formerDevices`).
        public let formerDevices: [Device]
        /// The version the iPad Blueprint asks for.
        public let iPadTargetVersion: String
        /// What a Mac on target reports: the newest release of macOS 27.
        public let macTargetVersion: String
        public let iPadBlueprintID: String
        public let macBlueprintID: String
        public let iPadBlueprintName: String
        public let macBlueprintName: String
        /// Jamf Pro group IDs and names.
        public let iPadGroupID: String
        public let macGroupID: String
        public let iPadGroupName: String
        public let macGroupName: String
        let iPadGroupDescription: String
        let macGroupDescription: String
        /// Contoso’s static Spare iPads group (empty) and Loaner Macs group; nil when the organization has none.
        public let spareIPadGroupID: String?
        public let loanerMacGroupID: String?
        /// The Macs of the static Loaner Macs group, which no Blueprint reaches.
        let loanerMacNumbers: Set<Int>
        /// The Platform API device groups the Blueprints are scoped to.
        public let iPadPlatformGroupID: String
        public let macPlatformGroupID: String
        /// When the Blueprints were last changed: reports before it are old.
        public let updateStartedDaysAgo: Int
        /// The iPad Blueprint’s deadline, in days from now, at 17:00 in each device’s local time.
        public let deadlineInDays: Int
        /// The Mac Blueprint enforces minor updates this many days after Apple releases them, at `macDeploymentTime`.
        public let macDelayDays: Int
        public let macDeploymentTime: String
        /// Whether the iPad Blueprint has an iOS step besides its iPadOS one.
        let hasIOSStep: Bool
        /// The rules of the earlier refreshes in `pastRefreshes` (four and five days back).
        let earlierIPadTarget: String
        let earlierMacDelayDays: Int
        let detailsURL: String
        /// The inventory’s building and department of an iPad.
        let building: String
        let department: String
        /// The organization’s content caches.
        public let caching: DemoContentCaching.Organization

        public static func == (lhs: Organization, rhs: Organization) -> Bool { lhs.name == rhs.name }
        public func hash(into hasher: inout Hasher) { hasher.combine(name) }

        public var devices: [Device] { iPads + macs }

        // MARK: The two organizations

        /// Contoso’s: the statics of `DemoSoftwareUpdate` and `DemoContentCaching`.
        public static let contoso = Organization(
            name: DemoSamples.organization, iPads: DemoSoftwareUpdate.iPads, macs: DemoSoftwareUpdate.macs,
            formerDevices: DemoSoftwareUpdate.formerDevices,
            iPadTargetVersion: DemoSoftwareUpdate.targetVersion, macTargetVersion: DemoSoftwareUpdate.targetVersion,
            iPadBlueprintID: DemoSoftwareUpdate.iPadBlueprintID, macBlueprintID: DemoSoftwareUpdate.macBlueprintID,
            iPadBlueprintName: "Contoso – iPad Update", macBlueprintName: "Contoso – Mac Update",
            iPadGroupID: DemoSoftwareUpdate.iPadGroupID, macGroupID: DemoSoftwareUpdate.macGroupID,
            iPadGroupName: "Field iPads", macGroupName: "Studio Macs",
            iPadGroupDescription: "iPads of the field team", macGroupDescription: "Macs of the design studio",
            spareIPadGroupID: DemoSoftwareUpdate.spareIPadGroupID, loanerMacGroupID: DemoSoftwareUpdate.loanerMacGroupID,
            loanerMacNumbers: DemoSoftwareUpdate.loanerMacNumbers,
            iPadPlatformGroupID: DemoSoftwareUpdate.iPadPlatformGroupID, macPlatformGroupID: DemoSoftwareUpdate.macPlatformGroupID,
            updateStartedDaysAgo: DemoSoftwareUpdate.updateStartedDaysAgo, deadlineInDays: DemoSoftwareUpdate.deadlineInDays,
            macDelayDays: DemoSoftwareUpdate.macDelayDays, macDeploymentTime: DemoSoftwareUpdate.macDeploymentTime,
            hasIOSStep: true, earlierIPadTarget: "27.0.1", earlierMacDelayDays: 14,
            detailsURL: "https://intranet.contoso.example/updates", building: "Contoso HQ", department: "Field Team",
            caching: .contoso)

        /// Contoso Europe’s: a second Jamf tenant of the same company, smaller,
        /// with another iPad target (27.0.2) and the same Mac Blueprint name.
        public static let contosoEurope = Organization(
            name: DemoSamples.europeOrganization,
            iPads: [
                DemoSoftwareUpdate.ipad(301, "Shop iPad 01", "iPad Air 11-inch (M2)", "iPad14,8", "27.0.2", "Europe/Paris", .onTarget,
                                        statusAtContact: true, serialPrefix: europeSerialPrefix),
                DemoSoftwareUpdate.ipad(302, "Shop iPad 02", "iPad Air (5th generation)", "iPad13,18", "27.0.1", "Europe/Berlin",
                                        .downloading("27.0.2"), serialPrefix: europeSerialPrefix),
                DemoSoftwareUpdate.ipad(303, "Shop iPad 03", "iPad Pro 11-inch (M4)", "iPad16,3", "27.0.1", "Europe/Madrid",
                                        .failed("27.0.2", reason: "DownloadFailed: The network connection was lost.", count: 2),
                                        serialPrefix: europeSerialPrefix),
            ],
            macs: [
                DemoSoftwareUpdate.mac(401, "Office Mac 01", "MacBook Air (13-inch, M3, 2024)", "Mac15,12", "J613AP", "27.1", .onTarget,
                                       statusAtContact: true, serialPrefix: europeSerialPrefix),
                DemoSoftwareUpdate.mac(402, "Office Mac 02", "MacBook Air (13-inch, M2, 2022)", "Mac14,2", "J413AP", "27.0.1",
                                       .downloading("27.1"), serialPrefix: europeSerialPrefix),
                DemoSoftwareUpdate.mac(403, "Office Mac 03", "MacBook Air (13-inch, M3, 2024)", "Mac15,12", "J613AP", "27.0.1", .idle,
                                       serialPrefix: europeSerialPrefix),
                // offline for a month
                DemoSoftwareUpdate.mac(404, "Office Mac 04", "MacBook Air (13-inch, M2, 2022)", "Mac14,2", "J413AP", "27.0.1",
                                       .quietSince(days: 30), contact: 30, serialPrefix: europeSerialPrefix),
            ],
            formerDevices: [],
            iPadTargetVersion: "27.0.2", macTargetVersion: DemoSoftwareUpdate.targetVersion,
            iPadBlueprintID: DemoSamples.uuid(0xb511), macBlueprintID: DemoSamples.uuid(0xb512),
            iPadBlueprintName: "Contoso Europe – iPad Update", macBlueprintName: "Contoso – Mac Update",
            iPadGroupID: "511", macGroupID: "611", iPadGroupName: "Shop iPads", macGroupName: "Office Macs",
            iPadGroupDescription: "iPads of the shops", macGroupDescription: "Macs of the offices",
            spareIPadGroupID: nil, loanerMacGroupID: nil, loanerMacNumbers: [],
            iPadPlatformGroupID: DemoSamples.uuid(0xd711), macPlatformGroupID: DemoSamples.uuid(0xd712),
            updateStartedDaysAgo: 10, deadlineInDays: 5, macDelayDays: 14, macDeploymentTime: "17:00",
            hasIOSStep: false, earlierIPadTarget: "27.0.1", earlierMacDelayDays: 21,
            detailsURL: "https://intranet.contoso.example/updates/europe", building: "Contoso Lyon", department: "Shops",
            caching: .contosoEurope)

        static let europeSerialPrefix = "ZZDEMOE"

        // MARK: Installing

        /// Hands the paths of the demo Platform API to this organization’s
        /// update server and adds its two Blueprints and its caching Blueprint.
        public func install(on platform: DemoJamfPlatformServer, now: Date = Date()) {
            let server = DemoSoftwareUpdateServer(now: now, organization: self)
            for path in DemoSoftwareUpdateServer.paths { platform.route(path, to: server) }
            platform.add(blueprints(now: now) + [DemoContentCaching.blueprint(now: now, of: caching)])
        }

        /// The iPad Blueprint’s deadline as Blueprints write it: the device’s local time.
        public func deadline(now: Date) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
            let day = calendar.date(byAdding: .day, value: deadlineInDays, to: now) ?? now
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            return String(format: "%04d-%02d-%02dT17:00:00", parts.year ?? 2026, parts.month ?? 1, parts.day ?? 1)
        }

        // MARK: Declarations

        /// The Mac Blueprint’s minor updates: one pair per version range, for
        /// the boards that run it. The range for macOS 27 stops at 27.0.1, so a
        /// Mac on 27.0.2 gets no update from it.
        public var macPairs: [DeclarationPair] {
            [
                macPair(1, "^27[.]0([.][0-1])?$", boards: ["J413AP", "J613AP"]),
                macPair(2, "^26[.][0-5]([.][0-9]+)*$", boards: ["J413AP", "J613AP"]),
                macPair(3, "^15[.]([0-6]([.][0-9]+)*|7([.][0-3])?)$", boards: ["J413AP", "J613AP", "J132AP"]),
            ]
        }

        /// The iPad Blueprint: one pair per step, each step for its OS family.
        public var iPadPairs: [DeclarationPair] {
            var pairs = [DeclarationPair(blueprintID: iPadBlueprintID, step: 1, number: 1,
                                         predicate: "@status(device.operating-system.family) == 'iPadOS'", family: .iPad,
                                         versions: nil, boards: [])]
            if hasIOSStep {
                // the iOS step: for iPhones, never for these iPads
                pairs.append(DeclarationPair(blueprintID: iPadBlueprintID, step: 2, number: 1,
                                             predicate: "@status(device.operating-system.family) == 'iOS'", family: nil,
                                             versions: nil, boards: []))
            }
            return pairs
        }

        private func macPair(_ number: Int, _ versions: String, boards: [String]) -> DeclarationPair {
            let list = boards.map { "\"\($0)\"" }.joined(separator: ", ")
            return DeclarationPair(
                blueprintID: macBlueprintID, step: 1, number: number,
                predicate: "status.device.operating-system.family == \"macOS\" AND status.device.operating-system.version MATCHES "
                    + "\"\(versions)\" AND status.softwareupdate.device-id IN {\(list)}",
                family: .mac, versions: versions, boards: boards)
        }

        /// The Blueprint pairs a device holds: none for the Loaner Macs, which
        /// no Blueprint reaches.
        func pairs(for device: Device) -> [DeclarationPair] {
            if loanerMacNumbers.contains(device.number) { return [] }
            return device.family == .mac ? macPairs : iPadPairs
        }

        /// The version a device on target reports.
        func targetVersion(of family: Family) -> String {
            family == .mac ? macTargetVersion : iPadTargetVersion
        }

        // MARK: History

        /// Five earlier daily refreshes per Blueprint, oldest first, as
        /// `DemoSoftwareUpdate.pastRefreshes(now:)` describes; without pilot
        /// devices, no pilot group is in the scope.
        public func pastRefreshes(now: Date = Date()) -> [PastRefresh] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
            let earlierDeadline = calendar.date(byAdding: .day, value: -3, to: now) ?? now
            let parts = calendar.dateComponents([.year, .month, .day], from: earlierDeadline)
            let earlierLocal = String(format: "%04d-%02d-%02dT17:00:00", parts.year ?? 2026, parts.month ?? 1, parts.day ?? 1)
            var refreshes: [PastRefresh] = []
            for (blueprint, family) in [(iPadBlueprintID, Family.iPad), (macBlueprintID, Family.mac)] {
                let current = devices.filter { $0.family == family && $0.state == .onTarget && $0.betaEnrollment == nil }.map(\.number)
                let former = formerDevices.filter { $0.family == family }
                let pilot = JamfPro.DeviceGroup(groupID: "699", name: family == .iPad ? "Pilot iPads" : "Pilot Macs", isSmart: false,
                                                kind: family == .iPad ? .mobileDevice : .computer)
                for daysAgo in (1...5).reversed() {
                    let earlier = daysAgo > 3
                    let enforcement: JamfPlatform.SoftwareUpdateBlock.Enforcement = switch (family, earlier) {
                    case (.iPad, true): .specific(targetOSVersion: earlierIPadTarget, targetLocalDateTime: earlierLocal, detailsURL: nil)
                    case (.mac, true): .semantic(minorEnforceAfterDays: earlierMacDelayDays, deploymentTime: "17:00")
                    case (.iPad, false):
                        .specific(targetOSVersion: iPadTargetVersion, targetLocalDateTime: deadline(now: now), detailsURL: detailsURL)
                    case (.mac, false): .semantic(minorEnforceAfterDays: macDelayDays, deploymentTime: macDeploymentTime)
                    }
                    let piloting = (2...3).contains(daysAgo) && !former.isEmpty
                    refreshes.append(PastRefresh(daysAgo: daysAgo, blueprintID: blueprint, enforcement: enforcement,
                                                 extraScopeGroup: piloting ? pilot : nil,
                                                 onTarget: Set(current.dropLast(min(daysAgo, current.count))),
                                                 formerMembers: piloting ? former : []))
                }
            }
            return refreshes
        }

        // MARK: Blueprints

        func blueprints(now: Date) -> [LosslessJSON.Object] {
            let updated = DemoWorld.iso(daysAgo: Double(updateStartedDaysAgo), from: now, fractional: true)
            func update(_ predicate: String?, name: String) -> LosslessJSON {
                var step: [LosslessJSON.Object.Member] = [
                    .init(key: "name", value: .string(name)),
                    .init(key: "components", value: .array([.object(LosslessJSON.Object([
                        "identifier": .string("com.jamf.ddm.sw-updates"),
                        "configuration": .object(LosslessJSON.Object([
                            "enforcementType": .string("MANUAL"),
                            "targetOSVersion": .string(iPadTargetVersion),
                            "targetLocalDateTime": .string(deadline(now: now)),
                            "detailsURL": .object(LosslessJSON.Object(["Value": .string(detailsURL),
                                                                       "Included": .bool(true)])),
                        ])),
                    ]))])),
                ]
                if let predicate { step.append(.init(key: "activationPredicate", value: .string(predicate))) }
                return .object(LosslessJSON.Object(step))
            }
            let minorUpdates = LosslessJSON.object(LosslessJSON.Object([
                .init(key: "name", value: .string("macOS")),
                .init(key: "components", value: .array([.object(LosslessJSON.Object([
                    "identifier": .string("com.jamf.ddm.sw-updates"),
                    "configuration": .object(LosslessJSON.Object([
                        "enforcementType": .string("AUTOMATIC"), "strategy": .string("SEMANTIC"),
                        "rules": .object(LosslessJSON.Object(["minor": .object(LosslessJSON.Object([
                            "enforceAfterDays": .number(.init(macDelayDays)), "deploymentTime": .string(macDeploymentTime)]))])),
                    ])),
                ])), .object(LosslessJSON.Object([
                    "identifier": .string("com.jamf.ddm.software-update-settings"),
                    "configuration": .object(LosslessJSON.Object([
                        "RecommendedCadence": .object(LosslessJSON.Object(["Value": .string("All"), "Included": .bool(true)])),
                        "AutomaticActions": .object(LosslessJSON.Object([
                            "Download": .object(LosslessJSON.Object(["Value": .string("AlwaysOn"), "Included": .bool(true)]))])),
                    ])),
                ]))])),
            ]))
            func blueprint(_ id: String, _ name: String, group: String, steps: [LosslessJSON]) -> LosslessJSON.Object {
                LosslessJSON.Object([
                    "id": .string(id),
                    "name": .string(name),
                    "description": .string(id == macBlueprintID ? "Minor updates \(macDelayDays) days after release"
                                            : "Everyone on \(iPadTargetVersion) within \(deadlineInDays) days"),
                    "created": .string(DemoWorld.iso(daysAgo: 40, from: now, fractional: true)),
                    "updated": .string(updated),
                    "deploymentState": .object(LosslessJSON.Object([
                        "state": .string("DEPLOYED"),
                        "lastDeployment": .object(LosslessJSON.Object(["started": .string(updated), "state": .string("SUCCEEDED")])),
                    ])),
                    "scope": .object(LosslessJSON.Object(["deviceGroups": .array([.string(group)])])),
                    "steps": .array(steps),
                ])
            }
            var iPadSteps = [update("@status(device.operating-system.family) == 'iPadOS'", name: "iPadOS")]
            if hasIOSStep { iPadSteps.append(update("@status(device.operating-system.family) == 'iOS'", name: "iOS")) }
            return [
                blueprint(iPadBlueprintID, iPadBlueprintName, group: iPadPlatformGroupID, steps: iPadSteps),
                blueprint(macBlueprintID, macBlueprintName, group: macPlatformGroupID, steps: [minorUpdates]),
            ]
        }
    }
}
