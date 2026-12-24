import Foundation

extension JamfPlatform {
    /// Values the Blueprints API returns masked (2.2.0). On Jamf Pro 11.34.1
    /// a Wi-Fi payload’s `Password`, and `UserName`, `UserPassword` and
    /// `OuterIdentity` in its `EAPClientConfiguration`, come back as ten
    /// asterisks. Jamf accepts the mask back only in a payload with the same
    /// `payloadIdentifier` that already holds the value; with a new
    /// identifier, in a payload that never had the value or in a new
    /// Blueprint it answers 400 `VALIDATION_FAILURE`, and leaving the key out
    /// deletes the stored value.
    ///
    /// This finds masks in a Blueprint’s configuration profile payloads and
    /// says where each one is. It never returns a value.
    public enum MaskedValues {
        /// The component that carries configuration profile payloads.
        public static let profileComponent = "com.jamf.ddm-configuration-profile"

        /// Where one masked value is.
        public struct Location: Hashable, Sendable {
            /// `steps[stepIndex]`, and the step’s name when it has one.
            public var stepIndex: Int
            public var stepName: String?
            /// `components[componentIndex]` of that step.
            public var componentIndex: Int
            /// `configuration.payloadContent[payloadIndex]` of that component.
            public var payloadIndex: Int
            public var payloadType: String?
            public var payloadIdentifier: String?
            public var payloadDisplayName: String?
            /// The path inside the payload, e.g. `[.key("EAPClientConfiguration"), .key("UserPassword")]`.
            public var keyPath: [LosslessJSON.PathComponent]

            public init(stepIndex: Int, stepName: String?, componentIndex: Int, payloadIndex: Int,
                        payloadType: String?, payloadIdentifier: String?, payloadDisplayName: String?,
                        keyPath: [LosslessJSON.PathComponent]) {
                self.stepIndex = stepIndex
                self.stepName = stepName
                self.componentIndex = componentIndex
                self.payloadIndex = payloadIndex
                self.payloadType = payloadType
                self.payloadIdentifier = payloadIdentifier
                self.payloadDisplayName = payloadDisplayName
                self.keyPath = keyPath
            }

            /// The key inside the payload, nested keys joined with dots, e.g.
            /// `Password` or `EAPClientConfiguration.UserPassword`; an array
            /// element is written as its index, e.g. `Items.0.Secret`.
            public var key: String {
                keyPath.map { part in
                    switch part {
                    case .key(let key): key
                    case .index(let index): String(index)
                    }
                }.joined(separator: ".")
            }

            /// The payload: `steps[i].components[j].configuration.payloadContent[k]`.
            public var payloadPath: [LosslessJSON.PathComponent] {
                [.key("steps"), .index(stepIndex), .key("components"), .index(componentIndex),
                 .key("configuration"), .key("payloadContent"), .index(payloadIndex)]
            }

            /// The masked value itself, from the Blueprint’s top level.
            public var path: [LosslessJSON.PathComponent] { payloadPath + keyPath }

            /// The payload’s name for a person: its display name, else its
            /// type, else “a payload”.
            public var payloadName: String {
                if let name = payloadDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
                if let type = payloadType, !type.isEmpty { return type }
                return "a payload"
            }
        }

        /// A string that holds only asterisks, four or more: a value Jamf masked.
        public static func isMask(_ text: String) -> Bool {
            text.count >= 4 && text.allSatisfy { $0 == "*" }
        }

        /// Every masked value in the configuration profile payloads of
        /// `steps` (a Blueprint’s `steps` array), in order. Other components
        /// aren’t looked at.
        public static func locations(inSteps steps: LosslessJSON?) -> [Location] {
            var found: [Location] = []
            for (stepIndex, step) in (steps?.arrayValue ?? []).enumerated() {
                for (componentIndex, component) in (step["components"]?.arrayValue ?? []).enumerated()
                where component["identifier"]?.stringValue == profileComponent {
                    let payloads = component["configuration"]?["payloadContent"]?.arrayValue ?? []
                    for (payloadIndex, payload) in payloads.enumerated() {
                        for keyPath in maskedPaths(in: payload) {
                            found.append(Location(
                                stepIndex: stepIndex, stepName: step["name"]?.stringValue,
                                componentIndex: componentIndex, payloadIndex: payloadIndex,
                                payloadType: payload["payloadType"]?.stringValue,
                                payloadIdentifier: payload["payloadIdentifier"]?.stringValue,
                                payloadDisplayName: payload["payloadDisplayName"]?.stringValue,
                                keyPath: keyPath))
                        }
                    }
                }
            }
            return found
        }

        /// The paths under `json` whose value is a mask.
        static func maskedPaths(in json: LosslessJSON) -> [[LosslessJSON.PathComponent]] {
            switch json {
            case .string(let text):
                return isMask(text) ? [[]] : []
            case .array(let items):
                return items.enumerated().flatMap { index, item in maskedPaths(in: item).map { [.index(index)] + $0 } }
            case .object(let object):
                return object.members.flatMap { member in maskedPaths(in: member.value).map { [.key(member.key)] + $0 } }
            default:
                return []
            }
        }
    }
}

extension JamfPlatform.BlueprintDetail {
    /// Every value Jamf returned masked in this Blueprint’s configuration
    /// profile payloads (2.2.0).
    public var maskedValues: [JamfPlatform.MaskedValues.Location] {
        JamfPlatform.MaskedValues.locations(inSteps: steps)
    }
}
