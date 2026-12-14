import Foundation

/// Consolidates many app scans into one baseline view. Pure functions over
/// scan results, so nothing here guesses at what is installed.
enum FleetAnalyzer {

    // MARK: - Recommended PPPC per app

    /// What the Recommended preset would configure for one app: personal-data
    /// services the app does not declare are denied; everything else is left
    /// for macOS to prompt. Deterministic and based only on the bundle.
    static func recommendedPPPC(for entry: FleetAppEntry) -> [PPPCEntry] {
        PPPCPresetService.entries(for: .recommended, declaredServices: entry.signature.declaredPrivacyServices)
            .filter { $0.decision != nil }
    }

    static func recommendationSummary(for entry: FleetAppEntry) -> String {
        let entries = recommendedPPPC(for: entry)
        guard !entries.isEmpty else { return "No rules suggested" }
        return entries.compactMap { item in item.decision.map { "\(item.service.displayName)=\($0.rawValue)" } }.joined(separator: "; ")
    }

    // MARK: - Findings

    static func findings(for entries: [FleetAppEntry]) -> [FleetFinding] {
        var out: [FleetFinding] = []
        func names(_ list: [FleetAppEntry]) -> [String] {
            list.map { $0.signature.appName }.sorted()
        }

        let unsigned = entries.filter { !$0.signature.isSigned }
        if !unsigned.isEmpty {
            out.append(FleetFinding(
                severity: .warning,
                title: "Unsigned or ad-hoc signed apps",
                detail: "PPPC and extension payloads cannot be generated for these, because there is no code requirement to pin a rule to.",
                apps: names(unsigned)
            ))
        }

        let noTeam = entries.filter { $0.signature.isSigned && $0.signature.teamIdentifier == nil }
        if !noTeam.isEmpty {
            out.append(FleetFinding(
                severity: .info,
                title: "Signed apps with no Team ID",
                detail: "Usually Apple system apps. System-extension approvals need a Team ID, so none can be generated for these.",
                apps: names(noTeam)
            ))
        }

        let byBundleID = Dictionary(grouping: entries.filter { $0.signature.bundleIdentifier != nil }, by: { $0.signature.bundleIdentifier ?? "" })
        for (bundleID, group) in byBundleID.sorted(by: { $0.key < $1.key }) where group.count > 1 {
            out.append(FleetFinding(
                severity: .warning,
                title: "Duplicate bundle ID: \(bundleID)",
                detail: "The same app is installed in \(group.count) places. A PPPC rule matches every copy that satisfies its code requirement.",
                apps: group.map { $0.signature.appPath }.sorted()
            ))
        }

        let withExtensions = entries.filter { !$0.extensions.isEmpty }
        if !withExtensions.isEmpty {
            out.append(FleetFinding(
                severity: .info,
                title: "Apps that ship system or network extensions",
                detail: "Each needs an approval payload, or users will be prompted and network filters may be blocked.",
                apps: names(withExtensions)
            ))
        }

        let withRootItems = entries.filter { entry in
            entry.backgroundItems.contains { $0.kind == .launchDaemon || $0.kind == .privilegedHelper }
        }
        if !withRootItems.isEmpty {
            out.append(FleetFinding(
                severity: .info,
                title: "Apps with root daemons or privileged helpers",
                detail: "These run as root outside a user session. Review before approving them in a Managed Login Items payload.",
                apps: names(withRootItems)
            ))
        }

        let broad = entries.filter { $0.signature.declaredPrivacyServices.count >= 5 }
        if !broad.isEmpty {
            out.append(FleetFinding(
                severity: .warning,
                title: "Apps declaring many privacy services",
                detail: "These declare five or more protected-data services. Confirm each is actually needed.",
                apps: names(broad)
            ))
        }

        for row in serviceMatrix(for: entries) where row.apps.count >= 3 {
            out.append(FleetFinding(
                severity: .info,
                title: "\(row.apps.count) apps declare \(row.service.displayName)",
                detail: "A shared baseline for \(row.service.displayName) may be easier to manage than per-app rules.",
                apps: row.apps
            ))
        }

        return out.sorted { lhs, rhs in
            lhs.severity != rhs.severity ? lhs.severity > rhs.severity : lhs.title < rhs.title
        }
    }

    // MARK: - Service matrix

    /// For each privacy service some app declares, the apps that declare it,
    /// most sensitive service first.
    static func serviceMatrix(for entries: [FleetAppEntry]) -> [FleetServiceRow] {
        PPPCService.allCases.compactMap { service -> FleetServiceRow? in
            let apps = entries
                .filter { $0.signature.declaredPrivacyServices.contains(service) }
                .map { $0.signature.appName }
                .sorted()
            return apps.isEmpty ? nil : FleetServiceRow(service: service, apps: apps)
        }
        .sorted { lhs, rhs in
            if lhs.service.riskLevel != rhs.service.riskLevel { return lhs.service.riskLevel > rhs.service.riskLevel }
            if lhs.apps.count != rhs.apps.count { return lhs.apps.count > rhs.apps.count }
            return lhs.service.displayName < rhs.service.displayName
        }
    }

    // MARK: - CSV

    static func csv(_ entries: [FleetAppEntry]) -> String {
        let header = ["App", "Bundle ID", "Version", "Team ID", "Signed", "Notarized", "Declared privacy services", "System extensions", "Background items", "Exposure score", "Recommended PPPC (Recommended preset)", "Path"]
        var lines = [header.map(csvField).joined(separator: ",")]
        for entry in entries {
            let signature = entry.signature
            let row: [String] = [
                signature.appName,
                signature.bundleIdentifier ?? "",
                signature.shortVersion ?? "",
                signature.teamIdentifier ?? "",
                signature.isSigned ? "yes" : "no",
                signature.isNotarized ? "yes" : "no",
                signature.declaredPrivacyServices.map(\.displayName).joined(separator: "; "),
                "\(entry.extensions.count)",
                "\(entry.backgroundItems.count)",
                "\(entry.exposureScore)",
                recommendationSummary(for: entry),
                signature.appPath
            ]
            lines.append(row.map(csvField).joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    /// Quotes fields that need it, and neutralises spreadsheet formulas: app
    /// names come from bundles, so a leading `=` must not execute in Excel.
    static func csvField(_ raw: String) -> String {
        var value = raw
        if let first = value.first, "=+-@".contains(first) {
            value = "'" + value
        }
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    // MARK: - Markdown

    static func markdown(_ result: FleetScanResult, findings: [FleetFinding]) -> String {
        let formatter = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append("# Fleet privacy baseline")
        lines.append("")
        lines.append("- Folder scanned: \(result.directory)")
        lines.append("- Scanned: \(formatter.string(from: result.scannedAt))")
        lines.append("- Apps scanned: \(result.entries.count), failed: \(result.failures.count)")
        lines.append("")

        lines.append("## Findings")
        lines.append("")
        if findings.isEmpty {
            lines.append("None.")
        }
        for finding in findings {
            lines.append("- [\(finding.severity.label)] **\(finding.title)**: \(finding.detail)")
            if !finding.apps.isEmpty {
                lines.append("  - \(finding.apps.joined(separator: ", "))")
            }
        }
        lines.append("")

        lines.append("## Declared privacy services")
        lines.append("")
        let matrix = serviceMatrix(for: result.entries)
        if matrix.isEmpty {
            lines.append("No app declares a protected-data service.")
        }
        for row in matrix {
            lines.append("- \(row.service.displayName) (\(row.service.riskLevel.label)): \(row.apps.joined(separator: ", "))")
        }
        lines.append("")

        lines.append("## Highest exposure")
        lines.append("")
        for entry in result.entries.prefix(15) {
            lines.append("- \(entry.signature.appName): \(entry.exposureScore)")
        }
        lines.append("")
        lines.append("## Suggested PPPC rules (Recommended preset)")
        lines.append("")
        lines.append("Personal-data services an app does not declare are denied; declared ones are left for macOS to prompt. Review each before building a profile.")
        lines.append("")
        for entry in result.entries.prefix(15) {
            lines.append("- \(entry.signature.appName): \(recommendationSummary(for: entry))")
        }

        if !result.failures.isEmpty {
            lines.append("")
            lines.append("## Could not scan")
            lines.append("")
            for failure in result.failures {
                lines.append("- \(failure.path): \(failure.message)")
            }
        }
        lines.append("")
        lines.append("> Exposure reflects what apps declare in their bundles, not what has been granted on any Mac.")
        return lines.joined(separator: "\n")
    }
}
