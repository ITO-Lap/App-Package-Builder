import Foundation
import CryptoKit

enum MDMExportTarget: String, CaseIterable, Identifiable {
    case jamfPro = "Jamf Pro"
    case kandji = "Kandji"
    case intune = "Microsoft Intune"
    case workspaceOne = "Workspace ONE UEM"
    case gitOps = "GitOps bundle"

    var id: String { rawValue }

    var folderSuffix: String {
        switch self {
        case .jamfPro: return "jamf"
        case .kandji: return "kandji"
        case .intune: return "intune"
        case .workspaceOne: return "workspaceone"
        case .gitOps: return "gitops"
        }
    }
}

enum MDMExportError: LocalizedError {
    case folderExists(String)

    var errorDescription: String? {
        switch self {
        case .folderExists(let name):
            return "\(name) already exists at that location. Choose a different location or remove it first."
        }
    }
}

/// Writes a finished profile into the layout each MDM expects. Nothing here
/// talks to an MDM: files are written for review and manual upload, matching
/// the rest of Managed Settings. These layouts have not been verified against
/// live tenants, and every README says so.
struct MDMExportService {

    func export(
        profile: [String: Any],
        appName: String,
        bundleIdentifier: String,
        appVersion: String?,
        target: MDMExportTarget,
        lintIssues: [ProfileLintIssue],
        to directory: URL,
        generatedAt: Date = Date()
    ) throws -> [URL] {
        let fileManager = FileManager.default
        let safeBundle = Self.safeName(bundleIdentifier)
        let folder = directory.appendingPathComponent("\(safeBundle)-\(target.folderSuffix)", isDirectory: true)
        guard !fileManager.fileExists(atPath: folder.path) else {
            throw MDMExportError.folderExists(folder.lastPathComponent)
        }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        let plistData = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
        let payloads = profile["PayloadContent"] as? [[String: Any]] ?? []
        let minimum = ProfileLinter.minimumMacOS(of: payloads)
        let profileName = "\(safeBundle)-ManagedSettings.mobileconfig"

        var written: [URL] = []
        func write(_ relativePath: String, _ data: Data) throws {
            let url = folder.appendingPathComponent(relativePath)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            written.append(url)
        }

        switch target {
        case .jamfPro:
            try write(profileName, plistData)
            try write("\(safeBundle)-jamf-classic-api.xml", Data(jamfClassicXML(profile: profile, plistData: plistData).utf8))
            try write("README.md", Data(readme(target: target, appName: appName, files: [profileName, "\(safeBundle)-jamf-classic-api.xml"], minimum: minimum, lintIssues: lintIssues).utf8))

        case .kandji, .intune:
            try write(profileName, plistData)
            try write("README.md", Data(readme(target: target, appName: appName, files: [profileName], minimum: minimum, lintIssues: lintIssues).utf8))

        case .workspaceOne:
            let customSettingsName = "\(safeBundle)-workspaceone-custom-settings.xml"
            try write(profileName, plistData)
            try write(customSettingsName, Data(try workspaceOneCustomSettings(payloads: payloads).utf8))
            try write("README.md", Data(readme(target: target, appName: appName, files: [profileName, customSettingsName], minimum: minimum, lintIssues: lintIssues).utf8))

        case .gitOps:
            try write("profile.mobileconfig", plistData)
            var payloadFiles: [String] = []
            for (index, payload) in payloads.enumerated() {
                let type = payload["PayloadType"] as? String ?? "unknown"
                let name = "payloads/\(String(format: "%02d", index + 1))-\(Self.safeName(type)).plist"
                try write(name, try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0))
                payloadFiles.append(name)
            }
            let manifest = gitOpsManifest(
                appName: appName, bundleIdentifier: bundleIdentifier, appVersion: appVersion,
                payloads: payloads, minimum: minimum, lintIssues: lintIssues,
                sha256: Self.sha256Hex(plistData), generatedAt: generatedAt
            )
            try write("manifest.json", manifest)
            try write("CHANGE-SUMMARY.md", Data(changeSummary(appName: appName, appVersion: appVersion, payloads: payloads, minimum: minimum, lintIssues: lintIssues, generatedAt: generatedAt).utf8))
            let scriptURL = folder.appendingPathComponent("open-pr.sh")
            try write("open-pr.sh", Data(openPullRequestScript(appName: appName, safeBundle: safeBundle).utf8))
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        }
        return written
    }

    // MARK: - GitOps pull request

    /// Single-quotes a value for safe use in a shell script.
    static func shellQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// A script the admin reads and runs themselves from the root of their MDM
    /// repository. This tool never runs git or opens the pull request.
    func openPullRequestScript(appName: String, safeBundle: String) -> String {
        let title = Self.shellQuote("Managed settings: \(appName)")
        let commit = Self.shellQuote("Update managed settings for \(appName)")
        let destination = Self.shellQuote("profiles/macos/\(safeBundle)")
        let branchPrefix = "managed-settings/\(safeBundle)"
        return """
        #!/bin/bash
        # Opens a pull request that adds this profile bundle to your MDM repository.
        # Read it first, then run it from the ROOT of that repository:
        #   JIRA_KEY=ABC-123 ./path/to/this/open-pr.sh
        # Needs git and the GitHub CLI (gh), already signed in.
        set -euo pipefail

        BUNDLE_DIR="$(cd "$(dirname "$0")" && pwd)"
        DEST=\(destination)
        TITLE=\(title)
        COMMIT_MESSAGE=\(commit)
        BRANCH="\(branchPrefix)-$(date +%Y%m%d%H%M%S)"

        command -v git >/dev/null || { echo "git is required." >&2; exit 1; }
        command -v gh >/dev/null || { echo "The GitHub CLI (gh) is required." >&2; exit 1; }
        git rev-parse --show-toplevel >/dev/null 2>&1 || { echo "Run this from inside your MDM git repository." >&2; exit 1; }
        [ -z "$(git status --porcelain)" ] || { echo "Your working tree has uncommitted changes. Commit or stash them first." >&2; exit 1; }

        if [ -n "${JIRA_KEY:-}" ]; then
          [[ "$JIRA_KEY" =~ ^[A-Z][A-Z0-9]+-[0-9]+$ ]] || { echo "JIRA_KEY must look like ABC-123." >&2; exit 1; }
          TITLE="[$JIRA_KEY] $TITLE"
          COMMIT_MESSAGE="[$JIRA_KEY] $COMMIT_MESSAGE"
        fi

        git switch -c "$BRANCH"
        mkdir -p "$DEST"
        cp -R "$BUNDLE_DIR/profile.mobileconfig" "$BUNDLE_DIR/payloads" "$BUNDLE_DIR/manifest.json" "$BUNDLE_DIR/CHANGE-SUMMARY.md" "$DEST/"
        git add "$DEST"
        git commit -m "$COMMIT_MESSAGE"
        git push -u origin "$BRANCH"
        gh pr create --title "$TITLE" --body-file "$BUNDLE_DIR/CHANGE-SUMMARY.md"

        """
    }

    // MARK: - Jamf Pro

    /// Body for `POST /JSSResource/osxconfigurationprofiles`. The scope is
    /// left empty on purpose, so uploading never deploys to any Mac.
    func jamfClassicXML(profile: [String: Any], plistData: Data) -> String {
        let name = profile["PayloadDisplayName"] as? String ?? "Managed Settings"
        let plistText = String(decoding: plistData, as: UTF8.self)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <os_x_configuration_profile>
          <general>
            <name>\(Self.xmlEscape(name))</name>
            <description>Generated by App Package Builder</description>
            <distribution_method>Install Automatically</distribution_method>
            <level>computer</level>
            <payloads>\(Self.xmlEscape(plistText))</payloads>
          </general>
          <scope>
            <all_computers>false</all_computers>
          </scope>
        </os_x_configuration_profile>
        """
    }

    // MARK: - Workspace ONE UEM

    /// The payload dictionaries only, with no plist or profile wrapper, as
    /// pasted into a Custom Settings payload. One `<dict>` per payload.
    func workspaceOneCustomSettings(payloads: [[String: Any]]) throws -> String {
        var blocks: [String] = []
        for payload in payloads {
            let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
            let text = String(decoding: data, as: UTF8.self)
            guard let start = text.range(of: "<dict>"), let end = text.range(of: "</dict>", options: .backwards) else { continue }
            blocks.append(String(text[start.lowerBound..<end.upperBound]))
        }
        return blocks.joined(separator: "\n")
    }

    // MARK: - README

    private func readme(target: MDMExportTarget, appName: String, files: [String], minimum: (version: String, reasons: [String])?, lintIssues: [ProfileLintIssue]) -> String {
        var lines: [String] = []
        lines.append("# \(appName): \(target.rawValue) export")
        lines.append("")
        lines.append("Files:")
        for file in files { lines.append("- `\(file)`") }
        lines.append("")
        lines.append("## Steps")
        switch target {
        case .jamfPro:
            lines.append("1. Computers > Configuration Profiles > Upload, then choose the `.mobileconfig`.")
            lines.append("2. Set the scope yourself; nothing is scoped by default.")
            lines.append("3. Alternatively POST the `-jamf-classic-api.xml` file to `/JSSResource/osxconfigurationprofiles`. Its scope is empty, so it deploys to no Mac until you add one.")
            lines.append("4. Jamf may rewrite payload UUIDs on upload. That is expected.")
        case .kandji:
            lines.append("1. Library > Add New > Custom Profile, then upload the `.mobileconfig`.")
            lines.append("2. Assign the library item to the Blueprint that covers the target Macs.")
        case .intune:
            lines.append("1. Devices > Configuration > Create > macOS > Templates > Custom, then upload the `.mobileconfig`.")
            lines.append("2. Set Deployment channel to Device channel. PPPC and extension payloads do not work on the user channel.")
            lines.append("3. Assign it to a pilot group first.")
        case .workspaceOne:
            lines.append("1. Devices > Profiles & Resources > Profiles > Add > Add Profile > macOS > Device Profile. PPPC and extension payloads need a Device profile, not a User profile.")
            lines.append("2. On General, set the name and assignment, and target a pilot smart group first.")
            lines.append("3. Add a Custom Settings payload and paste the whole contents of the `-workspaceone-custom-settings.xml` file. It holds one `<dict>` per payload, with no plist wrapper.")
            lines.append("4. Save & Publish.")
            lines.append("5. If your console version can import a `.mobileconfig` directly, you can use that file instead and skip the XML. UEM also has native payloads, such as Privacy Preferences, that you can use instead of raw XML.")
        case .gitOps:
            break
        }
        lines.append("")
        if let minimum {
            lines.append("Requires macOS \(minimum.version) or later (\(minimum.reasons.joined(separator: ", "))).")
            lines.append("")
        }
        lines.append(contentsOf: lintSection(lintIssues))
        lines.append("")
        lines.append("> This layout has not been verified against a live \(target.rawValue) tenant. Test on a pilot device before wider deployment.")
        return lines.joined(separator: "\n")
    }

    private func lintSection(_ issues: [ProfileLintIssue]) -> [String] {
        guard !issues.isEmpty else { return ["Lint: no issues."] }
        var lines = ["## Lint results"]
        for issue in issues {
            lines.append("- [\(issue.severity.label)] \(issue.message) Fix: \(issue.fix)")
        }
        return lines
    }

    // MARK: - GitOps

    private func gitOpsManifest(
        appName: String, bundleIdentifier: String, appVersion: String?,
        payloads: [[String: Any]], minimum: (version: String, reasons: [String])?,
        lintIssues: [ProfileLintIssue], sha256: String, generatedAt: Date
    ) -> Data {
        let payloadSummaries: [[String: Any]] = payloads.map {
            [
                "type": $0["PayloadType"] as? String ?? "unknown",
                "identifier": $0["PayloadIdentifier"] as? String ?? "",
                "displayName": $0["PayloadDisplayName"] as? String ?? ""
            ]
        }
        var manifest: [String: Any] = [
            "app": appName,
            "bundleIdentifier": bundleIdentifier,
            "generatedAt": ISO8601DateFormatter().string(from: generatedAt),
            "profileSHA256": sha256,
            "payloads": payloadSummaries,
            "lint": [
                "errors": lintIssues.filter { $0.severity == .error }.count,
                "warnings": lintIssues.filter { $0.severity == .warning }.count,
                "info": lintIssues.filter { $0.severity == .info }.count
            ]
        ]
        if let appVersion { manifest["appVersion"] = appVersion }
        if let minimum { manifest["minimumMacOS"] = minimum.version }
        return (try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// Deterministic text for the pull-request description.
    private func changeSummary(appName: String, appVersion: String?, payloads: [[String: Any]], minimum: (version: String, reasons: [String])?, lintIssues: [ProfileLintIssue], generatedAt: Date) -> String {
        var lines: [String] = []
        lines.append("# Managed Settings change: \(appName)\(appVersion.map { " \($0)" } ?? "")")
        lines.append("")
        lines.append("Generated \(ISO8601DateFormatter().string(from: generatedAt)).")
        lines.append("")
        lines.append("## Payloads")
        for payload in payloads {
            lines.append("- \(payload["PayloadDisplayName"] as? String ?? "Unnamed") (`\(payload["PayloadType"] as? String ?? "unknown")`)")
        }
        lines.append("")
        if let minimum {
            lines.append("Requires macOS \(minimum.version) or later (\(minimum.reasons.joined(separator: ", "))).")
            lines.append("")
        }
        lines.append(contentsOf: lintSection(lintIssues))
        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    static func safeName(_ raw: String) -> String {
        String(raw.map { character -> Character in
            character.isLetter || character.isNumber || character == "." || character == "-" ? character : "_"
        })
    }

    static func xmlEscape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
