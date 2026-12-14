import Foundation

/// Compares a saved baseline against a newer scan of the same app and
/// reports what an update would break or newly require, before the new
/// version is deployed. Pure and deterministic: every finding is a direct
/// difference between two real signature/bundle scans.
enum DriftAnalyzer {

    static func analyze(baseline: ManagedSettingsSnapshot, current: ManagedSettingsSnapshot) -> [DriftFinding] {
        var findings: [DriftFinding] = []
        findings += identityFindings(baseline: baseline, current: current)
        findings += privacyFindings(baseline: baseline, current: current)
        findings += extensionFindings(baseline: baseline, current: current)
        findings += backgroundItemFindings(baseline: baseline, current: current)
        return findings.sorted { lhs, rhs in
            lhs.severity != rhs.severity ? lhs.severity > rhs.severity : lhs.title < rhs.title
        }
    }

    // MARK: - Identity and signature

    private static func identityFindings(baseline: ManagedSettingsSnapshot, current: ManagedSettingsSnapshot) -> [DriftFinding] {
        let old = baseline.app
        let new = current.app
        let ruleCount = baseline.configuredPPPC.count
        var out: [DriftFinding] = []

        if old.bundleIdentifier != new.bundleIdentifier {
            out.append(DriftFinding(
                severity: .breaking,
                title: "Bundle identifier changed",
                detail: "\(old.bundleIdentifier ?? "none") → \(new.bundleIdentifier ?? "none"). Every payload in the profile is keyed to the bundle ID, so none of it will match the updated app.",
                recommendation: "Treat this as a different app: generate a new profile and retire the old one."
            ))
        }

        if old.teamIdentifier != new.teamIdentifier {
            out.append(DriftFinding(
                severity: .breaking,
                title: "Team ID changed",
                detail: "\(old.teamIdentifier ?? "none") → \(new.teamIdentifier ?? "none"). Code requirements and system-extension approvals are anchored to the Team ID.",
                recommendation: "Confirm the vendor change is legitimate, then regenerate PPPC and extension payloads from the new signature."
            ))
        }

        if old.codeRequirement != new.codeRequirement {
            let hasRules = ruleCount > 0
            out.append(DriftFinding(
                severity: hasRules ? .breaking : .warning,
                title: "Code requirement changed",
                detail: hasRules
                    ? "The profile pins \(ruleCount) PPPC rule(s) to the old code requirement. macOS will stop applying them to the updated app, so users will be prompted again or fall back to defaults."
                    : "The app's designated code requirement changed. No PPPC rules are configured in the baseline, so nothing breaks today.",
                recommendation: hasRules ? "Regenerate the PPPC payload from the updated app before deploying it." : "Regenerate any PPPC payload you add later from the updated app."
            ))
        }

        if old.isSigned && !new.isSigned {
            out.append(DriftFinding(
                severity: .breaking,
                title: "App is no longer signed",
                detail: "The baseline was signed; the updated app is not. PPPC and extension payloads cannot be generated without a signature.",
                recommendation: "Do not deploy this build."
            ))
        } else if old.isNotarized && !new.isNotarized {
            out.append(DriftFinding(
                severity: .warning,
                title: "Notarization ticket missing",
                detail: "The baseline had a stapled notarization ticket; the updated app does not.",
                recommendation: "Verify with the vendor that this build is notarized before deploying."
            ))
        }

        if old.shortVersion != new.shortVersion {
            out.append(DriftFinding(
                severity: .info,
                title: "Version changed",
                detail: "\(old.shortVersion ?? "unknown") → \(new.shortVersion ?? "unknown")",
                recommendation: "No action needed on its own."
            ))
        }
        return out
    }

    // MARK: - Privacy declarations

    private static func privacyFindings(baseline: ManagedSettingsSnapshot, current: ManagedSettingsSnapshot) -> [DriftFinding] {
        let oldSet = Set(baseline.app.declaredPrivacyServices)
        let newSet = Set(current.app.declaredPrivacyServices)
        var out: [DriftFinding] = []

        for service in newSet.subtracting(oldSet).sorted(by: { $0.displayName < $1.displayName }) {
            let recommendation: String
            if let existing = baseline.configuredPPPC[service.tccServiceKey] {
                recommendation = "The profile already sets \(service.displayName) to \(existing). Confirm that is still what you want."
            } else if service.capability == .allowOrDeny {
                recommendation = "Decide whether to Allow or Deny it in the profile, or leave users to be prompted."
            } else {
                recommendation = "A profile cannot silently allow this. Leave it prompting, or Deny it."
            }
            out.append(DriftFinding(
                severity: .warning,
                title: "New privacy request: \(service.displayName)",
                detail: "The updated app now declares \(service.displayName) usage in its Info.plist, so users will see a new permission prompt.",
                recommendation: recommendation
            ))
        }

        for service in oldSet.subtracting(newSet).sorted(by: { $0.displayName < $1.displayName }) {
            let hasRule = baseline.configuredPPPC[service.tccServiceKey] != nil
            out.append(DriftFinding(
                severity: .info,
                title: "Privacy request removed: \(service.displayName)",
                detail: "The updated app no longer declares \(service.displayName) usage.",
                recommendation: hasRule ? "Remove the now-unneeded \(service.displayName) rule from the profile." : "No action needed."
            ))
        }
        return out
    }

    // MARK: - System and network extensions

    private static func extensionFindings(baseline: ManagedSettingsSnapshot, current: ManagedSettingsSnapshot) -> [DriftFinding] {
        let oldByID = Dictionary(baseline.systemExtensions.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        let newByID = Dictionary(current.systemExtensions.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        let profileManagesExtensions = !baseline.approvedExtensionIdentifiers.isEmpty
        var out: [DriftFinding] = []

        for (identifier, ext) in newByID.sorted(by: { $0.key < $1.key }) {
            if let previous = oldByID[identifier] {
                if previous.teamIdentifier != ext.teamIdentifier {
                    out.append(DriftFinding(
                        severity: .breaking,
                        title: "Extension Team ID changed: \(identifier)",
                        detail: "\(previous.teamIdentifier ?? "none") → \(ext.teamIdentifier ?? "none"). System-extension approvals are keyed by Team ID, so the existing approval will not cover it.",
                        recommendation: "Regenerate the System/Network Extensions payload from the updated app."
                    ))
                }
            } else {
                let provider = ext.networkProviderKind.map { " (\($0.rawValue))" } ?? ""
                out.append(DriftFinding(
                    severity: profileManagesExtensions ? .breaking : .warning,
                    title: "New \(ext.pointKind.displayName): \(identifier)",
                    detail: "The updated app ships an extension that was not in the baseline\(provider). It is not covered by the profile, so macOS will ask for approval or block it.",
                    recommendation: "Review it, then approve it on the System Extensions or Network Extensions tab."
                ))
            }
        }

        for (identifier, ext) in oldByID.sorted(by: { $0.key < $1.key }) where newByID[identifier] == nil {
            let wasApproved = baseline.approvedExtensionIdentifiers.contains(identifier)
            out.append(DriftFinding(
                severity: .info,
                title: "Extension removed: \(identifier)",
                detail: "The updated app no longer includes this \(ext.pointKind.displayName.lowercased()).",
                recommendation: wasApproved ? "Remove its approval from the profile." : "No action needed."
            ))
        }
        return out
    }

    // MARK: - Background items

    private static func backgroundItemFindings(baseline: ManagedSettingsSnapshot, current: ManagedSettingsSnapshot) -> [DriftFinding] {
        let oldByID = Dictionary(baseline.backgroundItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newByID = Dictionary(current.backgroundItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [DriftFinding] = []

        for (id, item) in newByID.sorted(by: { $0.key < $1.key }) where oldByID[id] == nil {
            out.append(DriftFinding(
                severity: .warning,
                title: "New \(item.kind.rawValue): \(item.identifier)",
                detail: "This background item was not in the baseline and is not covered by the profile. macOS may show users a Background Items notification.",
                recommendation: item.kind == .privilegedHelper
                    ? "Review the privileged helper deliberately before approving it."
                    : "Add it on the Background Items tab if it should be allowed to run."
            ))
        }

        for (id, item) in oldByID.sorted(by: { $0.key < $1.key }) where newByID[id] == nil {
            let wasManaged = baseline.managedBackgroundItemIDs.contains(id)
            out.append(DriftFinding(
                severity: .info,
                title: "Background item removed: \(item.identifier)",
                detail: "The updated app no longer includes this \(item.kind.rawValue).",
                recommendation: wasManaged ? "Remove its rule from the profile." : "No action needed."
            ))
        }
        return out
    }
}

/// Renders a drift comparison as Markdown for change tickets and audit
/// evidence.
enum DriftReportFormatter {
    static func markdown(baseline: ManagedSettingsSnapshot, current: ManagedSettingsSnapshot, findings: [DriftFinding], generatedAt: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append("# Update impact report: \(current.app.appName)")
        lines.append("")
        lines.append("- Bundle ID: \(baseline.app.bundleIdentifier ?? "unknown")")
        lines.append("- Baseline: version \(baseline.app.shortVersion ?? "unknown"), saved \(formatter.string(from: baseline.capturedAt))")
        lines.append("- Compared: version \(current.app.shortVersion ?? "unknown")")
        lines.append("- Generated: \(formatter.string(from: generatedAt))")
        lines.append("")

        let breaking = findings.filter { $0.severity == .breaking }.count
        let warnings = findings.filter { $0.severity == .warning }.count
        let info = findings.filter { $0.severity == .info }.count
        lines.append("**\(breaking) breaking, \(warnings) warning, \(info) info**")
        lines.append("")

        if findings.isEmpty {
            lines.append("No drift detected.")
        } else {
            for finding in findings {
                lines.append("## [\(finding.severity.label)] \(finding.title)")
                lines.append("")
                lines.append(finding.detail)
                lines.append("")
                lines.append("Recommendation: \(finding.recommendation)")
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }
}
