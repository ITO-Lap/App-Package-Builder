import Foundation

/// Turns the configured Managed Settings into an auditable risk report. Risk
/// levels, scores and control references are deterministic. Business
/// justifications are never invented: they come only from the admin, and an
/// empty one is reported as missing.
enum ComplianceMapper {

    static func report(
        app: AppSignatureInfo,
        pppcEntries: [PPPCEntry],
        extensions: [DetectedSystemExtension],
        approvedExtensionIDs: Set<String>,
        backgroundItems: [DetectedBackgroundItem],
        managedItemIDs: Set<String>,
        justifications: [String: String],
        generatedAt: Date = Date()
    ) -> ComplianceReport {
        var items: [ComplianceItem] = []
        items += pppcItems(app: app, entries: pppcEntries, justifications: justifications)
        items += extensionItems(extensions: extensions, approved: approvedExtensionIDs, justifications: justifications)
        items += backgroundItemEntries(items: backgroundItems, managed: managedItemIDs, justifications: justifications)

        items.sort { lhs, rhs in
            if lhs.risk != rhs.risk { return lhs.risk > rhs.risk }
            return lhs.subject < rhs.subject
        }
        return ComplianceReport(
            generatedAt: generatedAt,
            appName: app.appName,
            bundleIdentifier: app.bundleIdentifier,
            teamIdentifier: app.teamIdentifier,
            isSigned: app.isSigned,
            isNotarized: app.isNotarized,
            items: items
        )
    }

    // MARK: - Privacy permissions

    private static func pppcItems(app: AppSignatureInfo, entries: [PPPCEntry], justifications: [String: String]) -> [ComplianceItem] {
        let declared = Set(app.declaredPrivacyServices)
        return entries.compactMap { entry -> ComplianceItem? in
            guard let decision = entry.decision else { return nil }
            let service = entry.service
            let key = "pppc:\(service.tccServiceKey)"

            let points: Int
            switch decision {
            case .allow: points = service.riskLevel.weight
            case .allowStandardUserToApprove: points = max(1, service.riskLevel.weight / 2)
            case .deny: points = 0
            }

            var evidence: [String] = []
            if declared.contains(service) {
                evidence.append("The app declares \(service.displayName) usage in its Info.plist.")
            } else if service.usageDescriptionKeys.isEmpty {
                evidence.append("This service has no Info.plist usage key, so the app's need for it cannot be verified from the bundle.")
            } else {
                evidence.append("The app does not declare \(service.displayName) usage in its Info.plist.")
            }
            if decision != .deny {
                evidence.append("The rule is pinned to the app's code requirement.")
            }

            let controls: [ControlReference] = decision == .allow
                ? [ControlCatalog.nistLeastPrivilege, ControlCatalog.soc2LogicalAccess, ControlCatalog.soc2LeastPrivilege, ControlCatalog.glbaAccessControls, ControlCatalog.naicAccessControls, ControlCatalog.cisPrivacy]
                : [ControlCatalog.nistLeastPrivilege, ControlCatalog.nistLeastFunctionality]

            let rationale = decision == .deny
                ? "Denied, which reduces exposure. \(service.riskRationale)"
                : service.riskRationale

            return ComplianceItem(
                key: key,
                category: "Privacy permission",
                subject: service.displayName,
                decision: decision.rawValue,
                risk: service.riskLevel,
                riskPoints: points,
                silentGrant: decision == .allow,
                evidence: evidence,
                rationale: rationale,
                controls: controls,
                justification: justifications[key] ?? ""
            )
        }
    }

    // MARK: - System and network extensions

    private static func extensionItems(extensions: [DetectedSystemExtension], approved: Set<String>, justifications: [String: String]) -> [ComplianceItem] {
        extensions.filter { approved.contains($0.identifier) }.map { ext in
            let key = "sysext:\(ext.identifier)"
            let risk: RiskLevel = ext.pointKind == .unknown ? .medium : .high

            var controls = [ControlCatalog.nistLeastFunctionality, ControlCatalog.nistUserInstalledSoftware, ControlCatalog.soc2MaliciousSoftware]
            switch ext.pointKind {
            case .networkExtension: controls.append(ControlCatalog.nistBoundaryProtection)
            case .endpointSecurity: controls.append(ControlCatalog.nistSystemMonitoring)
            case .driverExtension, .unknown: break
            }

            var evidence = ["Team ID: \(ext.teamIdentifier ?? "none")", "Found at \(ext.bundlePath)"]
            if let provider = ext.networkProviderKind {
                evidence.append("Provider type: \(provider.rawValue)")
            }

            return ComplianceItem(
                key: key,
                category: ext.pointKind.displayName,
                subject: ext.identifier,
                decision: "Approved without user prompt",
                risk: risk,
                riskPoints: risk.weight,
                silentGrant: true,
                evidence: evidence,
                rationale: "Runs with elevated system access and can inspect or alter system behavior.",
                controls: controls,
                justification: justifications[key] ?? ""
            )
        }
    }

    // MARK: - Background items

    private static func backgroundItemEntries(items: [DetectedBackgroundItem], managed: Set<String>, justifications: [String: String]) -> [ComplianceItem] {
        items.filter { managed.contains($0.id) }.map { item in
            let key = "bgitem:\(item.id)"
            let runsAsRoot = item.kind == .launchDaemon || item.kind == .privilegedHelper
            let risk: RiskLevel = runsAsRoot ? .high : .medium

            return ComplianceItem(
                key: key,
                category: item.kind.rawValue,
                subject: item.identifier,
                decision: "Approved to run without user prompt",
                risk: risk,
                riskPoints: risk.weight,
                silentGrant: true,
                evidence: ["Found at \(item.path)"],
                rationale: runsAsRoot ? "Runs as root outside any user session." : "Runs in the background in the user's session.",
                controls: [ControlCatalog.nistLeastFunctionality, ControlCatalog.soc2MaliciousSoftware],
                justification: justifications[key] ?? ""
            )
        }
    }
}

/// Renders the report as Markdown evidence for an audit file.
enum ComplianceReportFormatter {

    static func markdown(_ report: ComplianceReport) -> String {
        let formatter = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append("# Privacy and access risk report: \(report.appName)")
        lines.append("")
        lines.append("- Bundle ID: \(report.bundleIdentifier ?? "unknown")")
        lines.append("- Team ID: \(report.teamIdentifier ?? "none")")
        lines.append("- Signed: \(report.isSigned ? "yes" : "no"), notarized: \(report.isNotarized ? "yes" : "no")")
        lines.append("- Generated: \(formatter.string(from: report.generatedAt))")
        lines.append("")
        lines.append("**Risk score \(report.score), rated \(report.rating.label).** \(report.items.count) item(s), \(report.unjustifiedCount) silent high-risk grant(s) without a justification.")
        lines.append("")

        if report.items.isEmpty {
            lines.append("No permissions, extensions or background items are configured.")
        }

        for item in report.items {
            lines.append("## \(item.subject) (\(item.category))")
            lines.append("")
            lines.append("- Decision: \(item.decision)")
            lines.append("- Risk: \(item.risk.label), \(item.riskPoints) point(s)")
            lines.append("- Why it matters: \(item.rationale)")
            for evidence in item.evidence { lines.append("- Evidence: \(evidence)") }
            let justification = item.justification.trimmingCharacters(in: .whitespacesAndNewlines)
            if justification.isEmpty {
                lines.append("- Business justification: **NOT PROVIDED**\(item.silentGrant && item.risk >= .high ? " (required for a silent high-risk grant)" : "")")
            } else {
                lines.append("- Business justification: \(justification)")
            }
            lines.append("- Related controls:")
            for control in item.controls {
                lines.append("  - \(control.framework) \(control.id): \(control.title)")
            }
            lines.append("")
        }

        lines.append("## Sign-off")
        lines.append("")
        lines.append("Reviewed by: ______________________  Date: ____________")
        lines.append("")
        lines.append("> \(ControlCatalog.disclaimer)")
        return lines.joined(separator: "\n")
    }
}
