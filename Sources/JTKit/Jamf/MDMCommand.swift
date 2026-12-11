import Foundation

/// The MDM commands the apps send to Jamf Pro, Jamf School and Intune
/// devices, with the rules every app follows: what each one is called and
/// does, whether it can be undone, how it is confirmed, whether it needs a
/// PIN, whether it works over the Platform API, its Jamf Pro privilege, and
/// on Intune its Graph action and permission.
///
/// Which commands an app offers, and the confirmation screens, stay in the
/// app; the texts and rules are here, so every app that sends commands asks
/// the same way.
public nonisolated enum MDMCommand: String, CaseIterable, Sendable, Hashable {
    case lockComputer
    case wipeComputer
    /// A Mac on Jamf Pro (1.15.0). It can ask the user instead of restarting
    /// at once (`notifyingUser`, macOS 11.4 and later).
    case restartComputer
    /// A Mac on Jamf Pro (1.15.0).
    case shutDownComputer
    case blankPush
    case renewProfile
    case redeployFramework
    case updateInventory
    case lockMobile
    case clearPasscode
    case restartMobile
    case shutDownMobile
    case wipeMobile
    case unmanage
    /// Deletes the device’s record, leaving the device itself alone. In the
    /// list for Intune only (Graph’s `DELETE managedDevices/{id}`); the apps
    /// remove Jamf Pro and Jamf School records their own way.
    case deleteRecord

    public enum Product: Sendable, Hashable {
        case jamfPro
        case jamfSchool
        case intune
    }

    public enum DeviceKind: String, Sendable, Hashable, Codable {
        case computer
        case mobileDevice
    }

    public var title: String {
        switch self {
        case .lockComputer: "Lock Computer"
        case .wipeComputer: "Wipe Computer"
        case .restartComputer: "Restart Computer"
        case .shutDownComputer: "Shut Down Computer"
        case .blankPush: "Send Blank Push"
        case .renewProfile: "Renew MDM Profile"
        case .redeployFramework: "Redeploy Jamf Framework"
        case .updateInventory: "Update Inventory"
        case .lockMobile: "Lock Device"
        case .unmanage: "Remove MDM Profile"
        case .clearPasscode: "Clear Passcode"
        case .restartMobile: "Restart Device"
        case .shutDownMobile: "Shut Down Device"
        case .wipeMobile: "Wipe Device"
        case .deleteRecord: "Delete Record"
        }
    }

    /// The title on a product: Intune calls two of them by its own names,
    /// because the Jamf names mislead there: Intune’s sync is no inventory request, and a retired device’s
    /// record goes too.
    public func title(on product: Product) -> String {
        switch (product, self) {
        case (.intune, .updateInventory): "Sync Device"
        case (.intune, .unmanage): "Retire Device"
        default: title
        }
    }

    /// What the command does to the device, as the confirmation says it.
    ///
    /// - Parameter notifyingUser: Restart Computer asks the user to restart
    ///   instead (Apple’s `NotifyUser`); ignored by every other command.
    public func consequence(on product: Product, notifyingUser: Bool = false) -> String {
        if product == .intune, let text = intuneConsequence { return text }
        return switch self {
        case .lockComputer: "The Mac will lock immediately and require the PIN to be used again."
        case .wipeComputer: "All data on the Mac will be erased. This can’t be undone."
        case .restartComputer:
            notifyingUser
                ? "The Mac’s user is asked to restart when convenient and can dismiss the request. A Mac at the login window with no one logged in restarts immediately. Needs macOS 11.4 or later."
                : "The Mac will restart immediately. Unsaved work in open apps may be lost."
        case .shutDownComputer: "The Mac will shut down immediately and stay off until someone powers it back on. Unsaved work in open apps may be lost."
        case .blankPush: "The device will be asked to check in with MDM and process any pending commands."
        case .renewProfile: "The MDM enrollment profile will be renewed on the device."
        case .redeployFramework: "The Jamf management framework (the jamf binary) will be reinstalled on the Mac through MDM, so a Mac that stopped checking in but still responds to MDM checks in again."
        case .updateInventory: "The device will be asked to submit a fresh inventory report."
        case .lockMobile: "The device will lock immediately; the owner’s passcode unlocks it."
        case .unmanage:
            switch product {
            case .jamfPro: "The MDM profile is removed, so Jamf Pro can no longer manage the device. Its inventory record stays until you delete it."
            case .jamfSchool: "The MDM profile is removed, so Jamf School can no longer manage the device. Its record stays until you move it to the trash."
            case .intune: intuneConsequence ?? ""
            }
        case .clearPasscode: "The device passcode will be removed."
        case .restartMobile: "The device will restart immediately."
        case .shutDownMobile: "The device will shut down immediately and stay off until someone powers it back on."
        case .wipeMobile: "All data on the device will be erased. This can’t be undone."
        case .deleteRecord: "The device’s record will be deleted. The device itself isn’t changed."
        }
    }

    /// Intune’s own texts; nil for a command Intune doesn’t have.
    private var intuneConsequence: String? {
        switch self {
        case .updateInventory: "Intune asks the device to check in now, so it picks up pending policies and actions and reports its state."
        case .restartMobile: "The device will restart immediately."
        case .shutDownMobile: "The device will shut down immediately and stay off until someone powers it back on."
        case .lockMobile: "The device will lock immediately; the owner’s passcode unlocks it."
        case .clearPasscode: "Intune removes the device passcode. If a policy requires one, the user is asked to set a new one."
        case .wipeMobile: "All data on the device will be erased and it returns to factory settings. This can’t be undone."
        case .wipeComputer: "All data on the Mac will be erased and it returns to factory settings. This can’t be undone."
        case .unmanage: "The device is retired: company data and the management profile are removed, so Intune can no longer manage it. Its record is deleted too once the device acknowledges."
        case .deleteRecord: "The record will be deleted from Intune. The device itself stays enrolled and will reappear at its next check-in; Retire Device is what unmanages it."
        case .lockComputer, .restartComputer, .shutDownComputer, .blankPush, .renewProfile, .redeployFramework: nil
        }
    }

    /// Whether the command takes Apple’s `NotifyUser` option: Restart
    /// Computer only (1.15.0).
    public var canNotifyUser: Bool { self == .restartComputer }

    /// Shown with a destructive (red) button.
    public var isDestructive: Bool {
        switch self {
        case .wipeComputer, .wipeMobile, .lockComputer, .lockMobile, .unmanage, .deleteRecord: true
        default: false
        }
    }

    /// False for the commands nothing can undo: a wipe, removing the MDM
    /// profile or retiring (the device has to be enrolled again), and
    /// deleting a record. Their confirmation
    /// always names the connection, and asks for the number of devices when
    /// there are two or more (`Confirmation`).
    public var canBeUndone: Bool {
        switch self {
        case .wipeComputer, .wipeMobile, .unmanage, .deleteRecord: false
        default: true
        }
    }

    /// Lock and Wipe Computer on Jamf Pro ask for a 6-digit PIN, typed twice.
    /// Jamf School’s and Intune’s wipes take no PIN.
    public func needsPIN(on product: Product) -> Bool {
        product == .jamfPro && (self == .lockComputer || self == .wipeComputer)
    }

    /// Whether the Platform API gateway carries the command. Renew MDM Profile
    /// is accepted there but renews nothing (every UDID comes back as not
    /// processed), so it needs a direct connection.
    public var worksOverPlatformAPI: Bool {
        self != .renewProfile
    }

    public static let unavailableOverPlatformAPI = unavailableOverPlatformAPI(.renewProfile)

    /// "Renew MDM Profile doesn’t work over the Platform API. Use a Jamf Pro connection."
    public static func unavailableOverPlatformAPI(_ command: MDMCommand) -> String {
        "\(command.title) doesn’t work over the Platform API. Use a Jamf Pro connection."
    }

    /// Whether the command reaches this kind of device on the product. Jamf
    /// School has one device resource for Macs and mobile devices, so restart,
    /// inventory and unenroll reach both.
    ///
    /// Intune keeps one collection for every platform. Lock and Clear
    /// Passcode are for mobile devices only there: Graph accepts both
    /// against a Mac, and neither does what the name says on one.
    public func applies(to kind: DeviceKind, on product: Product) -> Bool {
        if product == .intune {
            return switch self {
            case .updateInventory, .restartMobile, .shutDownMobile, .unmanage, .deleteRecord: true
            case .lockMobile, .clearPasscode, .wipeMobile: kind == .mobileDevice
            case .wipeComputer: kind == .computer
            case .lockComputer, .restartComputer, .shutDownComputer, .blankPush, .renewProfile, .redeployFramework: false
            }
        }
        return switch (product, self) {
        // Jamf School restarts Macs with Restart Device and can’t shut them down
        case (.jamfPro, .restartComputer), (.jamfPro, .shutDownComputer):
            kind == .computer
        case (_, .restartComputer), (_, .shutDownComputer):
            false
        case (_, .lockComputer), (_, .wipeComputer), (_, .redeployFramework):
            kind == .computer
        case (.jamfPro, .updateInventory), (.jamfPro, .restartMobile),
             (_, .lockMobile), (_, .clearPasscode), (_, .shutDownMobile), (_, .wipeMobile):
            kind == .mobileDevice
        case (.jamfSchool, .updateInventory), (.jamfSchool, .restartMobile),
             (_, .blankPush), (_, .renewProfile), (_, .unmanage):
            true
        // Intune is answered above; Delete Record isn’t a Jamf command
        case (.intune, _), (_, .deleteRecord):
            false
        }
    }

    /// The Jamf Pro privilege the command needs, named when Jamf Pro refuses
    /// it. Every command also needs “View MDM command information in Jamf Pro
    /// API” (`JamfPro.Privilege.viewMDMCommandInformation`), and Redeploy
    /// Jamf Framework also needs “Read Computer Check-In”
    /// (`JamfPro.Privilege.readComputerCheckIn`); a refusal names both.
    /// `privileges(for:)` lists them all.
    public func privilege(for kind: DeviceKind) -> JamfPro.Privilege {
        switch self {
        case .lockComputer: .sendComputerRemoteLockCommand
        case .wipeComputer: .sendComputerRemoteWipeCommand
        case .restartComputer: .sendComputerRestartCommand
        case .shutDownComputer: .sendComputerShutDownCommand
        // Jamf Pro’s API description: v2/mdm/blank-push needs View MDM
        // command information (there is no "Send Blank Push")
        case .blankPush: .viewMDMCommandInformation
        case .renewProfile: .sendRenewMDMProfileCommand
        case .redeployFramework: .sendComputerInstallPackageCommand
        case .updateInventory: .sendInventoryRequestsToMobileDevices
        case .lockMobile: .sendMobileDeviceRemoteLockCommand
        case .clearPasscode: .sendMobileDeviceRemovePasscodeCommand
        case .restartMobile: .sendMobileDeviceRestartDeviceCommand
        case .shutDownMobile: .sendMobileDeviceShutDownCommand
        case .wipeMobile: .sendMobileDeviceRemoteWipeCommand
        case .unmanage: kind == .computer ? .sendComputerUnmanageCommand : .unmanageMobileDevices
        case .deleteRecord: kind == .computer ? .deleteComputers : .deleteMobileDevices
        }
    }

    /// Every Jamf Pro privilege the command needs, from all the requests it
    /// sends on Jamf Pro (directly or through the Platform API’s `/pro`), the
    /// command’s own (`privilege(for:)`) first (1.16.0). E.g. for an API
    /// role’s list, or a README’s permissions table:
    ///
    /// - Redeploy Jamf Framework: its own and “Read Computer Check-In”;
    /// - the commands sent through `v2/mdm/commands` (Lock, Restart, Shut
    ///   Down, Clear Passcode): their own and “View MDM command information
    ///   in Jamf Pro API”; Clear Passcode also “Read Mobile Devices”, for the
    ///   unlock token it reads first;
    /// - Blank Push: “View MDM command information in Jamf Pro API” and
    ///   “Send Declarative Management Command” (the DDM sync before it);
    /// - the others: their own only.
    ///
    /// Restart and Shut Down Device over the Platform API’s device actions
    /// need Jamf Account permissions instead, which this doesn’t list.
    public func privileges(for kind: DeviceKind) -> [JamfPro.Privilege] {
        let own = privilege(for: kind)
        let others: [JamfPro.Privilege] = switch self {
        // Jamf Pro’s API description lists both privileges for the redeploy
        case .redeployFramework: [.readComputerCheckIn]
        case .lockComputer, .lockMobile, .restartComputer, .restartMobile, .shutDownComputer, .shutDownMobile:
            [.viewMDMCommandInformation]
        case .clearPasscode: [.viewMDMCommandInformation, .readMobileDevices]
        case .blankPush: [.sendDeclarativeManagementCommand]
        case .wipeComputer, .wipeMobile, .renewProfile, .updateInventory, .unmanage, .deleteRecord: []
        }
        return [own] + others.filter { $0 != own }
    }

    /// On Intune: the Graph request the command is, for one managed device;
    /// nil for a command Intune doesn’t have. The path isn’t encoded yet:
    /// `Graph.Client` encodes it, and `perform` refuses an ID with `?`, `#`
    /// or `/`, which would change the request.
    public func intuneRequest(deviceID: String) -> (method: String, path: String, body: Data?)? {
        let device = "deviceManagement/managedDevices/\(deviceID)"
        return switch self {
        case .updateInventory: ("POST", "\(device)/syncDevice", nil)
        case .restartMobile: ("POST", "\(device)/rebootNow", nil)
        case .shutDownMobile: ("POST", "\(device)/shutDown", nil)
        case .lockMobile: ("POST", "\(device)/remoteLock", nil)
        case .clearPasscode: ("POST", "\(device)/resetPasscode", nil)
        // removes company data and the management profile; the record goes
        // once the device acknowledges
        case .unmanage: ("POST", "\(device)/retire", nil)
        // an explicit empty body: each of the action’s options changes what
        // survives, and leaving them out asks for a plain erase
        case .wipeComputer, .wipeMobile: ("POST", "\(device)/wipe", Data("{}".utf8))
        case .deleteRecord: ("DELETE", device, nil)
        case .lockComputer, .restartComputer, .shutDownComputer, .blankPush, .renewProfile, .redeployFramework: nil
        }
    }
}

// MARK: - Targets and plans

extension MDMCommand {
    /// One device a command is meant for.
    public struct Target: Sendable, Hashable {
        /// Shown in results and the activity log (masked in the bug report).
        public var serial: String
        /// The ID the product addresses the device’s record by: the Jamf Pro
        /// computer or mobile device ID, the Jamf School UDID, or the Intune
        /// managed device ID. The `jamfPro`, `jamfSchool` and `intune`
        /// constructors say which.
        public var recordID: String
        public var kind: DeviceKind
        public var udid: String?
        /// The UUID `v2/mdm/commands` and the DDM sync address devices by.
        public var managementID: String?

        public init(serial: String, recordID: String, kind: DeviceKind, udid: String? = nil, managementID: String? = nil) {
            self.serial = serial
            self.recordID = recordID
            self.kind = kind
            self.udid = udid
            self.managementID = managementID
        }

        /// A Jamf Pro record: `id` is the computer or mobile device ID.
        public static func jamfPro(serial: String, id: String, kind: DeviceKind, udid: String? = nil,
                                   managementID: String? = nil) -> Target {
            Target(serial: serial, recordID: id, kind: kind, udid: udid, managementID: managementID)
        }

        /// A Jamf School record, addressed by its UDID.
        public static func jamfSchool(serial: String, udid: String, kind: DeviceKind) -> Target {
            Target(serial: serial, recordID: udid, kind: kind, udid: udid)
        }

        /// An Intune record, addressed by its managed device ID.
        public static func intune(serial: String, managedDeviceID: String, kind: DeviceKind) -> Target {
            Target(serial: serial, recordID: managedDeviceID, kind: kind)
        }
    }

    /// Why a device doesn’t get the command.
    public enum SkipReason: Sendable, Hashable {
        /// The command isn’t for this kind of device.
        case notApplicable(DeviceKind)
        /// The address needs the record’s management ID, which the lookup didn’t return.
        case noManagementID
        /// Renew MDM Profile addresses devices by UDID.
        case noUDID
        /// The app found no record for it on the connection.
        case noRecord
        /// The run was stopped (a wait before a retry ended with
        /// `RequestWaits.cancelAll()`, or the task canceled) before this
        /// device’s request was sent (1.3.2).
        case stopped

        /// After "SERIAL: ", in results.
        public var line: String {
            switch self {
            case .notApplicable(.computer): "the command doesn’t apply to Macs."
            case .notApplicable(.mobileDevice): "the command doesn’t apply to mobile devices."
            case .noManagementID: "the record has no management ID. Run a fresh lookup first."
            case .noUDID: "the record has no UDID, so the MDM profile can’t be renewed. Run a fresh lookup first."
            case .noRecord: "no record on this connection."
            case .stopped: "not sent, stopped."
            }
        }

        /// "2 have no management ID", for the confirmation.
        public func phrase(count: Int) -> String {
            let one = count == 1
            return switch self {
            case .notApplicable(.computer): one ? "1 is a Mac" : "\(count) are Macs"
            case .notApplicable(.mobileDevice): one ? "1 is a mobile device" : "\(count) are mobile devices"
            case .noManagementID: one ? "1 has no management ID" : "\(count) have no management ID"
            case .noUDID: one ? "1 has no UDID" : "\(count) have no UDID"
            case .noRecord: one ? "1 has no record on this connection" : "\(count) have no record on this connection"
            case .stopped: one ? "1 wasn’t sent, stopped" : "\(count) weren’t sent, stopped"
            }
        }
    }

    public struct Skipped: Sendable, Hashable {
        public var target: Target
        public var reason: SkipReason

        public init(target: Target, reason: SkipReason) {
            self.target = target
            self.reason = reason
        }
    }

    /// Which devices will receive the command, known before it is sent.
    public struct Plan: Sendable, Hashable {
        public var receiving: [Target]
        public var skipped: [Skipped]

        public init(receiving: [Target], skipped: [Skipped]) {
            self.receiving = receiving
            self.skipped = skipped
        }

        /// Devices the command could be meant for: every one but those of
        /// the wrong kind.
        public var applicable: [Target] {
            receiving + skipped.filter { if case .notApplicable = $0.reason { false } else { true } }.map(\.target)
        }

        /// "5 selected, 3 will receive the command; 2 have no management ID.",
        /// nil when every selected device receives it.
        ///
        /// - Parameter extra: devices the app left out before planning (e.g.
        ///   no record on this connection), counted as selected.
        public func explanation(extra: [SkipReason: Int] = [:]) -> String? {
            var counts = extra
            for skip in skipped { counts[skip.reason, default: 0] += 1 }
            counts = counts.filter { $0.value > 0 }
            guard !counts.isEmpty else { return nil }
            let selected = receiving.count + counts.values.reduce(0, +)
            let order: [SkipReason] = [.noRecord, .noManagementID, .noUDID, .notApplicable(.computer), .notApplicable(.mobileDevice)]
            let reasons = order.compactMap { reason in counts[reason].map { reason.phrase(count: $0) } }
                .formatted(.list(type: .and))
            let receivingText = receiving.count == 1 ? "1 will receive the command" : "\(receiving.count) will receive the command"
            return "\(selected) selected, \(receivingText); \(reasons)."
        }
    }

    /// Which devices can get the command before anything is sent: the right
    /// kind of device, with the identifiers its address needs.
    ///
    /// - Parameter overPlatformAPI: Restart and Shut Down then go through the
    ///   Platform API’s device actions, by serial number, so they need no
    ///   management ID.
    public func plan(for targets: [Target], on product: Product, overPlatformAPI: Bool = false) -> Plan {
        var plan = Plan(receiving: [], skipped: [])
        for target in targets {
            if !applies(to: target.kind, on: product) {
                plan.skipped.append(Skipped(target: target, reason: .notApplicable(target.kind)))
            } else if let missing = missingIdentifier(target, on: product, overPlatformAPI: overPlatformAPI) {
                plan.skipped.append(Skipped(target: target, reason: missing))
            } else {
                plan.receiving.append(target)
            }
        }
        return plan
    }

    private func missingIdentifier(_ target: Target, on product: Product, overPlatformAPI: Bool) -> SkipReason? {
        guard product == .jamfPro else { return nil }
        switch self {
        case .renewProfile:
            return (target.udid ?? "").isEmpty ? .noUDID : nil
        // Restart and Shut Down Computer go to `v2/mdm/commands` also over
        // the Platform API, so they always need it
        case .lockComputer, .lockMobile, .clearPasscode, .blankPush, .restartComputer, .shutDownComputer:
            return (target.managementID ?? "").isEmpty ? .noManagementID : nil
        case .restartMobile, .shutDownMobile:
            return !overPlatformAPI && (target.managementID ?? "").isEmpty ? .noManagementID : nil
        case .wipeComputer, .wipeMobile, .unmanage, .redeployFramework, .updateInventory, .deleteRecord:
            return nil
        }
    }
}

// MARK: - Confirming

extension MDMCommand {
    /// How a command, or any other device action, is confirmed. The rules,
    /// the same in every app:
    /// - something that can’t be undone always names the connection, also
    ///   for one device;
    /// - with two or more devices it also asks to type their number;
    /// - a PIN is typed twice;
    /// - with no device to receive it, it can’t be confirmed.
    ///
    /// The app shows it: a dialog when nothing has to be typed, otherwise a
    /// sheet (`needsTyping`).
    public struct Confirmation: Sendable, Hashable {
        /// "Wipe Computer — ZZTESTMAC001", "Wipe Computer — 3 Devices".
        public var title: String
        /// What it does, e.g. the command’s consequence.
        public var message: String
        /// “On “Lab Jamf”.”, nil when the connection isn’t named.
        public var connectionLine: String?
        /// Why fewer devices than selected receive it, shown before typing.
        public var explanation: String?
        /// The number to type, nil when none is asked.
        public private(set) var typedCount: Int?
        public var asksPINTwice: Bool
        /// The button that sends.
        public var actionTitle: String
        public var isDestructive: Bool
        /// How many devices it goes to.
        public let deviceCount: Int
        /// The command it confirms, and where; nil for any other action.
        public private(set) var command: MDMCommand?
        public private(set) var product: Product?
        /// Restart Computer asks the user instead of restarting at once
        /// (1.15.0): what to pass on when sending.
        public private(set) var notifiesUser = false

        public static let pinLength = 6

        /// - Parameters:
        ///   - subject: the one device’s serial, or nil for "N Devices".
        ///   - count: how many devices it goes to.
        ///   - irreversible: names the connection, and asks for the number
        ///     from two devices.
        ///   - namesConnection: names the connection anyway (Jamf School’s
        ///     Move to Trash).
        ///   - asksNumber: asks for the number from two devices, or not,
        ///     whatever `irreversible` says (Apple’s migration deadlines).
        ///     Nil: as `irreversible`.
        public init(action actionTitle: String, subject: String?, count: Int, message: String,
                    irreversible: Bool, namesConnection: Bool = false, connectionName: String?,
                    needsPIN: Bool = false, explanation: String? = nil, isDestructive: Bool,
                    asksNumber: Bool? = nil) {
            let devices = count == 1 ? subject ?? "1 Device" : "\(count) Devices"
            title = "\(actionTitle) — \(devices)"
            self.message = message
            self.actionTitle = actionTitle
            if (irreversible || namesConnection), let connectionName, !connectionName.isEmpty {
                connectionLine = "On “\(connectionName)”."
            }
            self.explanation = explanation
            typedCount = (asksNumber ?? irreversible) && count >= 2 ? count : nil
            asksPINTwice = needsPIN
            self.isDestructive = isDestructive
            deviceCount = count
        }

        /// A command’s confirmation, from its plan.
        ///
        /// - Parameter notifyingUser: Restart Computer asks the user instead
        ///   of restarting at once; the message says so.
        public init(_ command: MDMCommand, plan: Plan, on product: Product, connectionName: String?,
                    extra: [SkipReason: Int] = [:], notifyingUser: Bool = false) {
            let receiving = plan.receiving
            self.init(action: command.title(on: product), subject: receiving.count == 1 ? receiving[0].serial : nil,
                      count: receiving.count,
                      message: command.consequence(on: product, notifyingUser: notifyingUser && command.canNotifyUser),
                      irreversible: !command.canBeUndone, connectionName: connectionName,
                      needsPIN: command.needsPIN(on: product), explanation: plan.explanation(extra: extra),
                      isDestructive: command.isDestructive)
            self.command = command
            self.product = product
            notifiesUser = notifyingUser && command.canNotifyUser
        }

        /// No device receives it: it is refused, never sent.
        public var isRefused: Bool { deviceCount < 1 }

        /// Something has to be typed, so a dialog can’t hold it. Also true
        /// when it is refused: the sheet shows why and can’t be confirmed.
        public var needsTyping: Bool { typedCount != nil || asksPINTwice || isRefused }

        /// What is still missing before it can be sent, nil when it can be.
        /// Never nil when it is refused.
        public func problem(typedCount typed: String = "", pin: String = "", pinAgain: String = "") -> String? {
            if isRefused { return "None of the selected devices can receive it." }
            if asksPINTwice {
                guard Self.isValidPIN(pin) else { return "Enter a \(Self.pinLength)-digit PIN." }
                guard pin == pinAgain else { return "The two PINs don’t match." }
            }
            if let typedCount, Int(typed.trimmingCharacters(in: .whitespaces)) != typedCount {
                return "Type \(typedCount) to confirm."
            }
            return nil
        }

        public static func isValidPIN(_ pin: String) -> Bool {
            pin.count == pinLength && pin.allSatisfy { $0.isASCII && $0.isNumber }
        }

        /// The answer to the confirmation, once nothing is missing: what a
        /// command that can’t be undone, or that takes a PIN, needs to be
        /// sent (`needsApproval(on:)`). Only a confirmation makes one.
        ///
        /// - Throws: `MDMCommand.Refusal` with `problem(...)` while something
        ///   is missing or it is refused.
        public func approve(typedCount typed: String = "", pin: String = "", pinAgain: String = "") throws -> Approval {
            if let problem = problem(typedCount: typed, pin: pin, pinAgain: pinAgain) {
                throw MDMCommand.Refusal(problem)
            }
            return Approval(command: command, product: product, deviceCount: deviceCount, pin: asksPINTwice ? pin : nil)
        }

        /// A confirmation that was answered, from `approve(...)`. The PIN in
        /// it is never printed.
        public struct Approval: Sendable, Hashable, CustomStringConvertible {
            /// The command confirmed and where; nil for a confirmation of
            /// another action, which no command accepts.
            public let command: MDMCommand?
            public let product: Product?
            public let deviceCount: Int
            let pin: String?

            fileprivate init(command: MDMCommand?, product: Product?, deviceCount: Int, pin: String?) {
                self.command = command
                self.product = product
                self.deviceCount = deviceCount
                self.pin = pin
            }

            public var description: String {
                "Approval(\(command?.rawValue ?? "no command"), \(deviceCount) device\(deviceCount == 1 ? "" : "s"))"
            }
        }
    }

    /// Whether sending it on `product` takes a `Confirmation.Approval`: a
    /// command that can’t be undone, or one that takes a PIN.
    public func needsApproval(on product: Product) -> Bool {
        !canBeUndone || needsPIN(on: product)
    }

    /// Refuses the command unless the approval is for it, on this product,
    /// and for `count` receiving devices (nil: any number). Without an
    /// approval, only a command that doesn’t need one passes.
    func check(_ approval: Confirmation.Approval?, on product: Product, receiving count: Int?) throws {
        guard let approval else {
            if needsApproval(on: product) {
                throw Refusal("\(title(on: product)) needs a confirmation first. Nothing was sent.")
            }
            return
        }
        guard approval.command == self, approval.product == product else {
            throw Refusal("The confirmation was for another action. Nothing was sent.")
        }
        if let count, approval.deviceCount != count {
            func devices(_ n: Int) -> String { n == 1 ? "1 device" : "\(n) devices" }
            throw Refusal("The confirmation was for \(devices(approval.deviceCount)), not \(devices(count)). Nothing was sent.")
        }
    }
}

// MARK: - Results

extension MDMCommand {
    /// What became of the command on one device.
    public enum Outcome: Sendable, Hashable {
        case sent
        /// Refused, with the message to show after the serial.
        case failed(String)
        /// Accepted, but the server says it did nothing for this device
        /// (Renew MDM Profile’s `udidsNotProcessed`, Blank Push’s `errorUuids`).
        case notProcessed
        case skipped(SkipReason)
    }

    public struct DeviceOutcome: Sendable, Hashable {
        public var target: Target
        public var outcome: Outcome

        public init(target: Target, outcome: Outcome) {
            self.target = target
            self.outcome = outcome
        }
    }

    /// The command’s result, device by device. A command is never repeated
    /// after a server error, only after a 429, when nothing was done.
    public struct Result: Sendable, Hashable {
        public var command: String
        public var outcomes: [DeviceOutcome]
        /// Something about the whole command, e.g. Blank Push sent without
        /// its visible DDM sync.
        public var warning: String?

        public init(command: String, outcomes: [DeviceOutcome], warning: String? = nil) {
            self.command = command
            self.outcomes = outcomes
            self.warning = warning
        }

        public var sent: [Target] { outcomes.filter { $0.outcome == .sent }.map(\.target) }

        /// The devices not sent to because the run was stopped (1.3.2).
        public var stopped: [Target] { outcomes.filter { $0.outcome == .skipped(.stopped) }.map(\.target) }

        /// The run was stopped before every device was sent to; `sent` holds
        /// those that were.
        public var wasStopped: Bool { !stopped.isEmpty }

        /// Every applicable device received it, and nothing needs saying.
        public var isComplete: Bool { problems == nil }

        /// What to show when not every applicable device received it: one
        /// line per device ("SERIAL: message"), devices the server didn’t
        /// process together, then the warning. Devices of the wrong kind
        /// aren’t listed: the command was never meant for them.
        public var problems: String? {
            var lines = [String]()
            var notProcessed = [String]()
            for item in outcomes {
                switch item.outcome {
                case .sent, .skipped(.notApplicable): break
                case .failed(let message): lines.append("\(item.target.serial): \(message)")
                case .skipped(let reason): lines.append("\(item.target.serial): \(reason.line)")
                case .notProcessed: notProcessed.append(item.target.serial)
                }
            }
            if !notProcessed.isEmpty {
                let names = notProcessed.joined(separator: ", ")
                lines.append(command == MDMCommand.renewProfile.title
                             ? "Jamf Pro accepted the request but renewed no profile for: \(names)"
                             : command == MDMCommand.blankPush.title
                             ? "Jamf Pro couldn’t deliver the blank push to: \(names)"
                             : "The server accepted \(command) but didn’t process it for: \(names)")
            }
            if let warning { lines.append(warning) }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
    }

    /// Thrown when nothing is sent at all: the connection can’t carry the
    /// command, no device has what its address needs, or the PIN is missing.
    public struct Refusal: Error, LocalizedError, Sendable, Hashable {
        public var message: String

        public init(_ message: String) {
            self.message = message
        }

        public var errorDescription: String? { message }
    }
}

// MARK: - Action entries

extension ActivityLog {
    /// One "Action" entry for a command: how many devices it went to, and
    /// every one it didn’t reach with the reason, in the note. Failed when a
    /// device failed or wasn’t processed (or `failure` says the whole command
    /// failed); a warning when devices were only skipped. Every device is
    /// masked in the bug-report export.
    public func recordCommand(
        _ title: String,
        outcomes: [MDMCommand.DeviceOutcome],
        warning: String? = nil,
        failure: String? = nil,
        service: String?,
        connection: String?
    ) {
        let serials = outcomes.map(\.target.serial)
        if let failure {
            append(.action("\(title) failed — \(failure)", failed: true, service: service,
                           connection: connection, devices: serials))
            return
        }
        let sent = outcomes.filter { $0.outcome == .sent }.count
        let stopped = outcomes.filter { $0.outcome == .skipped(.stopped) }.count
        let summary = stopped > 0
            ? "\(title) stopped: \(sent) sent, \(stopped) not sent"
            : sent == outcomes.count
            ? "Sent \(title) to \(Self.devices(sent))"
            : sent == 0 ? "\(title) reached none of the \(Self.devices(outcomes.count))"
            : "Sent \(title) to \(sent) of \(Self.devices(outcomes.count))"
        var lines = [String]()
        var failed = false
        for item in outcomes {
            switch item.outcome {
            case .sent: continue
            case .failed(let message):
                failed = true
                lines.append("\(item.target.serial): failed — \(message)")
            case .notProcessed:
                failed = true
                lines.append("\(item.target.serial): accepted, but not processed")
            case .skipped(.stopped):
                lines.append("\(item.target.serial): not sent, stopped")
            case .skipped(let reason):
                lines.append("\(item.target.serial): skipped — \(reason.line)")
            }
        }
        if let warning { lines.append(warning) }
        var entry = ActivityLogEntry.action(summary, note: lines.isEmpty ? nil : lines.joined(separator: "\n"),
                                            failed: failed, service: service, connection: connection, devices: serials)
        entry.isWarning = !failed && !lines.isEmpty
        append(entry)
    }

    static func devices(_ count: Int) -> String {
        count == 1 ? "1 device" : "\(count) devices"
    }
}
