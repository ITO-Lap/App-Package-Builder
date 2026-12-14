import Foundation

enum ProfileLintSeverity: Int, Comparable {
    case info = 0
    case warning = 1
    case error = 2

    static func < (lhs: ProfileLintSeverity, rhs: ProfileLintSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .info: return "Info"
        case .warning: return "Warning"
        case .error: return "Error"
        }
    }
}

struct ProfileLintIssue: Identifiable, Equatable {
    let severity: ProfileLintSeverity
    let ruleID: String
    let message: String
    let fix: String

    var id: String { "\(ruleID):\(message)" }
}

/// Static checks on a finished `.mobileconfig` dictionary, run before export.
/// Errors block export; warnings and info are shown but never block. Every
/// rule inspects the actual dictionary, so it also catches regressions in the
/// generators themselves.
enum ProfileLinter {

    static let pppcType = "com.apple.TCC.configuration-profile-policy"
    static let notificationsType = "com.apple.notificationsettings"
    static let systemExtensionType = "com.apple.system-extension-policy"
    static let loginItemsType = "com.apple.servicemanagement"
    static let preferencesType = "com.apple.ManagedClient.preferences"
    static let softwareUpdateType = "com.apple.SoftwareUpdate"

    static let knownPayloadTypes: Set<String> = [
        pppcType, notificationsType, systemExtensionType, loginItemsType, preferencesType, softwareUpdateType
    ]

    /// `RuleType` values Apple defines for Managed Login Items.
    static let validLoginItemRuleTypes: Set<String> = [
        "BundleIdentifier", "BundleIdentifierPrefix", "Label", "LabelPrefix", "TeamIdentifier"
    ]

    /// TCC services a profile can never silently allow; macOS ignores such rules.
    static let silentAllowUnsupportedServices: Set<String> = [
        "Camera", "Microphone", "ScreenCapture", "ListenEvent"
    ]

    static let highRiskServices: Set<String> = [
        "SystemPolicyAllFiles", "Accessibility", "SystemPolicySysAdminFiles"
    ]

    // MARK: - Entry point

    static func lint(profile: [String: Any]) -> [ProfileLintIssue] {
        guard let payloads = profile["PayloadContent"] as? [[String: Any]], !payloads.isEmpty else {
            return [make(.error, "empty-profile", "The profile contains no payloads.", "Configure at least one setting before exporting.")]
        }

        var issues = structureIssues(profile: profile, payloads: payloads)
        for payload in payloads {
            switch payload["PayloadType"] as? String ?? "" {
            case pppcType: issues += pppcIssues(payload)
            case notificationsType: issues += notificationIssues(payload)
            case systemExtensionType: issues += systemExtensionIssues(payload)
            case loginItemsType: issues += loginItemIssues(payload)
            case preferencesType: issues += preferenceIssues(payload)
            default: break
            }
        }

        if let minimum = minimumMacOS(of: payloads) {
            issues.append(make(.info, "minimum-macos", "This profile requires macOS \(minimum.version) or later (\(minimum.reasons.joined(separator: ", "))).", "Scope it to Macs that meet this, or older Macs will reject the profile."))
        }

        return issues.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            if lhs.ruleID != rhs.ruleID { return lhs.ruleID < rhs.ruleID }
            return lhs.message < rhs.message
        }
    }

    // MARK: - Minimum macOS

    /// The highest minimum macOS among the payloads, with the reasons. Only
    /// includes requirements documented for each payload type.
    static func minimumMacOS(of payloads: [[String: Any]]) -> (version: String, reasons: [String])? {
        var requirements: [(rank: Int, version: String, reason: String)] = []
        for payload in payloads {
            switch payload["PayloadType"] as? String ?? "" {
            case pppcType:
                requirements.append((1014, "10.14", "PPPC"))
                if let services = payload["Services"] as? [String: [[String: Any]]],
                   services.values.contains(where: { rules in rules.contains { $0["Authorization"] != nil } }) {
                    requirements.append((1100, "11", "PPPC Authorization key"))
                }
            case systemExtensionType:
                requirements.append((1015, "10.15", "System Extensions"))
            case notificationsType:
                requirements.append((1015, "10.15", "Notification settings"))
            case loginItemsType:
                requirements.append((1300, "13", "Managed Login Items"))
            default:
                break
            }
        }
        guard let highest = requirements.map(\.rank).max() else { return nil }
        let top = requirements.filter { $0.rank == highest }
        guard let version = top.first?.version else { return nil }
        return (version, top.map(\.reason))
    }

    // MARK: - Structure

    private static func structureIssues(profile: [String: Any], payloads: [[String: Any]]) -> [ProfileLintIssue] {
        var out: [ProfileLintIssue] = []

        for key in ["PayloadType", "PayloadIdentifier", "PayloadUUID", "PayloadVersion", "PayloadDisplayName"] where profile[key] == nil {
            out.append(make(.error, "missing-profile-key", "The profile is missing \(key).", "Regenerate the profile."))
        }
        if let type = profile["PayloadType"] as? String, type != "Configuration" {
            out.append(make(.error, "profile-type", "The top-level PayloadType is \"\(type)\", not \"Configuration\".", "Regenerate the profile."))
        }

        var identifiers: [String: Int] = [:]
        var uuids: [String: Int] = [:]
        if let id = profile["PayloadIdentifier"] as? String { identifiers[id, default: 0] += 1 }
        if let uuid = profile["PayloadUUID"] as? String { uuids[uuid, default: 0] += 1 }

        for (index, payload) in payloads.enumerated() {
            let label = payload["PayloadDisplayName"] as? String ?? "Payload \(index + 1)"
            for key in ["PayloadType", "PayloadIdentifier", "PayloadUUID", "PayloadVersion"] where payload[key] == nil {
                out.append(make(.error, "missing-payload-key", "\(label) is missing \(key).", "Regenerate the payload."))
            }
            if let id = payload["PayloadIdentifier"] as? String { identifiers[id, default: 0] += 1 }
            if let uuid = payload["PayloadUUID"] as? String {
                if UUID(uuidString: uuid) == nil {
                    out.append(make(.error, "invalid-uuid", "\(label) has an invalid PayloadUUID (\(uuid)).", "Regenerate the payload."))
                }
                uuids[uuid, default: 0] += 1
            }
            if let type = payload["PayloadType"] as? String, !knownPayloadTypes.contains(type) {
                out.append(make(.warning, "unknown-payload-type", "\(label) uses PayloadType \"\(type)\", which this tool does not recognise.", "Check the type against Apple's Configuration Profile Reference; macOS ignores unknown types."))
            }
        }

        for (id, count) in identifiers.sorted(by: { $0.key < $1.key }) where count > 1 {
            out.append(make(.error, "duplicate-identifier", "PayloadIdentifier \"\(id)\" is used \(count) times.", "Give every payload a unique identifier."))
        }
        for (uuid, count) in uuids.sorted(by: { $0.key < $1.key }) where count > 1 {
            out.append(make(.error, "duplicate-uuid", "PayloadUUID \(uuid) is used \(count) times.", "Give every payload a unique UUID."))
        }

        let deviceScopedTypes: Set<String> = [pppcType, systemExtensionType, loginItemsType]
        let needsDeviceScope = payloads.contains { deviceScopedTypes.contains($0["PayloadType"] as? String ?? "") }
        if needsDeviceScope && (profile["PayloadScope"] as? String) != "System" {
            out.append(make(.warning, "payload-scope", "PPPC, extension and login-item payloads need a device-level profile, but PayloadScope is not \"System\".", "Set PayloadScope to System, and deploy on the device channel."))
        }
        return out
    }

    // MARK: - PPPC

    private static func pppcIssues(_ payload: [String: Any]) -> [ProfileLintIssue] {
        guard let services = payload["Services"] as? [String: [[String: Any]]], !services.isEmpty else {
            return [make(.error, "pppc-no-services", "The PPPC payload has no Services.", "Set at least one permission, or remove the payload.")]
        }
        var out: [ProfileLintIssue] = []

        for (key, rules) in services.sorted(by: { $0.key < $1.key }) {
            let name = serviceName(key)

            let byIdentifier = Dictionary(grouping: rules, by: { $0["Identifier"] as? String ?? "" })
            if byIdentifier.values.contains(where: { $0.count > 1 }) {
                out.append(make(.warning, "pppc-duplicate-rule", "\(name) has more than one rule for the same app.", "Keep one rule per app and service."))
            }

            for rule in rules {
                if (rule["Identifier"] as? String ?? "").isEmpty {
                    out.append(make(.error, "pppc-no-identifier", "A \(name) rule has no Identifier.", "Regenerate it from a signed app."))
                }
                if (rule["CodeRequirement"] as? String ?? "").isEmpty {
                    out.append(make(.error, "pppc-no-code-requirement", "A \(name) rule has no CodeRequirement.", "Regenerate it from a signed app."))
                }

                let allowed = rule["Allowed"] as? Bool
                let authorization = rule["Authorization"] as? String
                if allowed == nil && authorization == nil {
                    out.append(make(.error, "pppc-no-decision", "A \(name) rule has neither Allowed nor Authorization.", "Choose Allow, Deny or Let User Approve."))
                }

                let silentAllow = allowed == true || authorization == "Allow"
                if silentAllow && silentAllowUnsupportedServices.contains(key) {
                    out.append(make(.error, "pppc-unsupported-allow", "\(name) cannot be silently allowed by a profile; macOS ignores the rule.", "Use Deny, or let standard users approve where offered."))
                }
                if silentAllow && highRiskServices.contains(key) {
                    out.append(make(.warning, "pppc-high-risk", "\(name) is silently granted. This is a high-risk permission.", "Record the business justification for audit."))
                }

                if key == "AppleEvents" {
                    let receiver = rule["AEReceiverIdentifier"] as? String ?? ""
                    let receiverRequirement = rule["AEReceiverCodeRequirement"] as? String ?? ""
                    if receiver.isEmpty || receiverRequirement.isEmpty {
                        out.append(make(.error, "pppc-apple-events-target", "The Apple Events rule has no target app identifier or code requirement.", "Set both the target bundle ID and its code requirement."))
                    }
                }
            }
        }
        return out
    }

    // MARK: - Notifications

    private static func notificationIssues(_ payload: [String: Any]) -> [ProfileLintIssue] {
        guard let entries = payload["NotificationSettings"] as? [[String: Any]], !entries.isEmpty else {
            return [make(.error, "notifications-empty", "The notifications payload has no NotificationSettings.", "Remove the payload or configure it.")]
        }
        var out: [ProfileLintIssue] = []
        for entry in entries {
            if (entry["BundleIdentifier"] as? String ?? "").isEmpty {
                out.append(make(.error, "notifications-no-bundle-id", "A notification entry has no BundleIdentifier.", "Regenerate it from a signed app."))
            }
            if let alertType = entry["AlertType"] as? Int, !(0...2).contains(alertType) {
                out.append(make(.error, "notifications-alert-type", "AlertType \(alertType) is out of range (0 to 2).", "Choose None, Banner or Alert."))
            }
            if entry["CriticalAlertEnabled"] as? Bool == true {
                out.append(make(.warning, "notifications-critical", "Critical alerts are enabled; they bypass Do Not Disturb.", "Enable only if the app genuinely needs it."))
            }
        }
        return out
    }

    // MARK: - System extensions

    private static func systemExtensionIssues(_ payload: [String: Any]) -> [ProfileLintIssue] {
        guard let allowed = payload["AllowedSystemExtensions"] as? [String: [String]], !allowed.isEmpty else {
            return [make(.error, "sysext-empty", "The system-extension payload approves nothing.", "Approve at least one detected extension, or remove the payload.")]
        }
        var out: [ProfileLintIssue] = []
        for (team, identifiers) in allowed.sorted(by: { $0.key < $1.key }) {
            if team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) == nil {
                out.append(make(.warning, "sysext-team-format", "\"\(team)\" does not look like a 10-character Team ID.", "Check it against the app's code signature."))
            }
            if identifiers.isEmpty {
                out.append(make(.error, "sysext-no-identifiers", "Team \(team) lists no extension identifiers.", "List the extensions to approve."))
            }
        }
        return out
    }

    // MARK: - Managed login items

    private static func loginItemIssues(_ payload: [String: Any]) -> [ProfileLintIssue] {
        guard let rules = payload["Rules"] as? [[String: Any]], !rules.isEmpty else {
            return [make(.error, "login-items-empty", "The managed login items payload has no Rules.", "Select at least one background item, or remove the payload.")]
        }
        var out: [ProfileLintIssue] = []
        for rule in rules {
            let type = rule["RuleType"] as? String ?? ""
            let value = rule["RuleValue"] as? String ?? ""
            if !validLoginItemRuleTypes.contains(type) {
                out.append(make(.error, "login-items-rule-type", "RuleType \"\(type)\" is not valid for managed login items.", "Use BundleIdentifier, BundleIdentifierPrefix, Label, LabelPrefix or TeamIdentifier."))
            }
            if value.isEmpty {
                out.append(make(.error, "login-items-no-value", "A managed login item rule has no RuleValue.", "Set the identifier to approve."))
            }
        }
        return out
    }

    // MARK: - Custom preferences

    private static func preferenceIssues(_ payload: [String: Any]) -> [ProfileLintIssue] {
        guard let content = payload["PayloadContent"] as? [String: Any], !content.isEmpty else {
            return [make(.error, "preferences-empty", "The custom preferences payload has no content.", "Add at least one preference, or remove the payload.")]
        }
        var out: [ProfileLintIssue] = []
        for (domain, value) in content.sorted(by: { $0.key < $1.key }) {
            guard let dict = value as? [String: Any], let forced = dict["Forced"] as? [[String: Any]], !forced.isEmpty else {
                out.append(make(.warning, "preferences-not-forced", "Domain \(domain) has no Forced settings, so nothing will be enforced.", "Regenerate the preference."))
                continue
            }
        }
        return out
    }

    // MARK: - Helpers

    private static func serviceName(_ key: String) -> String {
        PPPCService.allCases.first { $0.tccServiceKey == key }?.displayName ?? key
    }

    private static func make(_ severity: ProfileLintSeverity, _ ruleID: String, _ message: String, _ fix: String) -> ProfileLintIssue {
        ProfileLintIssue(severity: severity, ruleID: ruleID, message: message, fix: fix)
    }
}
