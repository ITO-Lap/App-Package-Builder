import Foundation

/// Renders `Detect.ps1`/`Requirements.ps1` text from a `DetectionRule` tree
/// and `WindowsPackageConfiguration`'s requirements fields. Pure string
/// templating — nothing here executes PowerShell; the generated text is only
/// ever run on a managed Windows endpoint, mirroring
/// `ScriptGeneratorService.generateDetectionScript`'s role for the macOS
/// flow.
final class WindowsDetectionGeneratorService {

    /// Renders a noninteractive detection script for `rules`. Always exits 0
    /// (detected/installed) or 1 (not detected) so Intune/Endpoint Central
    /// can read a single documented signal.
    func generateDetectionScript(rules: DetectionRule) -> String {
        var lines: [String] = []
        lines.append(contentsOf: scriptPreamble(title: "Detect"))
        lines.append("")
        lines.append("# Exit 0 = detected/installed. Exit 1 = not detected.")
        lines.append("")
        let helpers = requiredHelpers(for: rules)
        if !helpers.isEmpty {
            lines.append(helpers.joined(separator: "\n\n"))
            lines.append("")
        }
        lines.append("function Test-Rule {")
        lines.append(indent(renderRule(rules), by: 1))
        lines.append("}")
        lines.append("")
        lines.append("if (Test-Rule) {")
        lines.append("    Write-Output 'DETECTED'")
        lines.append("    exit 0")
        lines.append("} else {")
        lines.append("    Write-Output 'NOT_DETECTED'")
        lines.append("    exit 1")
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Renders a noninteractive requirements-check script from
    /// `configuration.requirements`, `minimumWindowsVersion`, and
    /// `architecture`. Exit 0 = all requirements met, exit 1 = not met.
    func generateRequirementsScript(configuration: WindowsPackageConfiguration) -> String {
        var lines: [String] = []
        lines.append(contentsOf: scriptPreamble(title: "Requirements"))
        lines.append("")
        lines.append("# Exit 0 = all requirements met. Exit 1 = a requirement failed.")
        lines.append("")
        lines.append("$failures = @()")
        lines.append("")

        lines.append("# Minimum Windows version: \(configuration.minimumWindowsVersion)")
        lines.append("$osVersion = [System.Environment]::OSVersion.Version")
        lines.append("$minVersion = [Version]'\(configuration.minimumWindowsVersion)'")
        lines.append("if ($osVersion -lt $minVersion) {")
        lines.append("    $failures += \"OS version $osVersion is below required $minVersion\"")
        lines.append("}")
        lines.append("")

        lines.append("# Architecture: \(configuration.architecture.rawValue)")
        lines.append("$requiredArch = '\(architectureCheckValue(configuration.architecture))'")
        lines.append("$actualArch = $env:PROCESSOR_ARCHITECTURE")
        lines.append("if ($requiredArch -ne 'any' -and $actualArch -notlike \"*$requiredArch*\") {")
        lines.append("    $failures += \"Processor architecture $actualArch does not match required $requiredArch\"")
        lines.append("}")
        lines.append("")

        for requirement in configuration.requirements {
            lines.append("# Requirement (admin-authored, not auto-verified beyond presence): \(escapeComment(requirement))")
            lines.append("Write-Output 'Requirement noted: \(escapeSingleQuoted(requirement))'")
        }
        lines.append("")

        lines.append("if ($failures.Count -gt 0) {")
        lines.append("    foreach ($f in $failures) { Write-Output \"REQUIREMENT_FAILED: $f\" }")
        lines.append("    exit 1")
        lines.append("} else {")
        lines.append("    Write-Output 'ALL_REQUIREMENTS_MET'")
        lines.append("    exit 0")
        lines.append("}")

        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Rule rendering

    /// Renders one `DetectionRule` node as a PowerShell expression body that
    /// returns `$true`/`$false` from the enclosing `Test-Rule` function.
    private func renderRule(_ rule: DetectionRule) -> String {
        switch rule {
        case .msiProductCode(let code):
            return renderMsiProductCode(code)
        case .registryValue(let path, let valueName, let expected):
            return renderRegistryValue(path: path, valueName: valueName, expected: expected, view: .both)
        case .registryValueInView(let path, let valueName, let expected, let view):
            return renderRegistryValue(path: path, valueName: valueName, expected: expected, view: view)
        case .uninstallDisplayVersion(let displayName, let comparator, let version):
            return renderUninstallDisplayVersion(displayName: displayName, comparator: comparator, version: version)
        case .perUserRegistryValue(let subKey, let valueName, let expected):
            return renderPerUserRegistryValue(subKey: subKey, valueName: valueName, expected: expected)
        case .perUserFileExists(let relativePath):
            return renderPerUserFileExists(relativePath: relativePath)
        case .fileExists(let path):
            return renderFileExists(path: path)
        case .fileVersion(let path, let comparator, let version):
            return renderFileVersion(path: path, comparator: comparator, version: version)
        case .powerShellCustom(let script):
            return renderPowerShellCustom(script: script)
        case .combined(let op, let rules):
            return renderCombined(operator: op, rules: rules)
        }
    }

    private func renderMsiProductCode(_ code: String) -> String {
        """
        # MSI product code lookup via the standard Uninstall registry keys
        # (both 64-bit and WOW6432Node views).
        $paths = @(
            "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\\(escapePowerShellString(code))",
            "HKLM:\\SOFTWARE\\WOW6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\\(escapePowerShellString(code))"
        )
        foreach ($p in $paths) {
            if (Test-Path $p) { return $true }
        }
        return $false
        """
    }

    private func renderRegistryValue(path: String, valueName: String, expected: String, view: DetectionRule.RegistryView) -> String {
        // Non-HKLM hives (HKCU, HKCR, HKU) have no 32/64-bit view to choose.
        guard let target = hklmTarget(path: path, requested: view) else {
            return """
            $regPath = "\(escapePowerShellString(path))"
            $regName = "\(escapePowerShellString(valueName))"
            if (-not (Test-Path $regPath)) { return $false }
            $actual = (Get-ItemProperty -Path $regPath -Name $regName -ErrorAction SilentlyContinue).$regName
            return ($null -ne $actual -and "$actual" -eq "\(escapePowerShellString(expected))")
            """
        }
        // Views are read explicitly through .NET so the result is the same in
        // 32-bit and 64-bit PowerShell hosts (Intune defaults to 32-bit).
        let views = target.views.map { "'\($0)'" }.joined(separator: ", ")
        return """
        $subKey = "\(escapePowerShellString(target.subKey))"
        $regName = "\(escapePowerShellString(valueName))"
        $expected = "\(escapePowerShellString(expected))"
        foreach ($view in @(\(views))) {
            $actual = Get-HklmValue -SubKey $subKey -Name $regName -View $view
            if ($null -ne $actual -and "$actual" -eq $expected) { return $true }
        }
        return $false
        """
    }

    private func renderUninstallDisplayVersion(displayName: String, comparator: DetectionRule.Comparator, version: String) -> String {
        """
        # Uninstall-key DisplayName/DisplayVersion lookup (64-bit and 32-bit
        # views). Unlike the MSI product code this survives major upgrades.
        $namePattern = "\(escapePowerShellString(displayName))"
        $requiredVersion = ConvertTo-DetectVersion '\(escapeSingleQuoted(version))'
        if ($null -eq $requiredVersion) { return $false }
        foreach ($view in @('x64', 'x86')) {
            $base = Open-HklmView $view
            try {
                $root = $base.OpenSubKey('SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall')
                if ($null -eq $root) { continue }
                try {
                    foreach ($entryName in $root.GetSubKeyNames()) {
                        $entry = $root.OpenSubKey($entryName)
                        if ($null -eq $entry) { continue }
                        try {
                            $displayName = $entry.GetValue('DisplayName')
                            if ($null -eq $displayName -or "$displayName" -notlike $namePattern) { continue }
                            $actualVersion = ConvertTo-DetectVersion "$($entry.GetValue('DisplayVersion'))"
                            if ($null -eq $actualVersion) { continue }
                            if ($actualVersion \(comparatorOperator(comparator)) $requiredVersion) { return $true }
                        } finally { $entry.Close() }
                    }
                } finally { $root.Close() }
            } finally { $base.Close() }
        }
        return $false
        """
    }

    private func renderPerUserRegistryValue(subKey: String, valueName: String, expected: String) -> String {
        """
        # Per-user (HKCU) check. Detection runs as SYSTEM, so look in the HKU
        # hive of every user profile that is currently loaded. Read-only: signed
        # out users' NTUSER.DAT files are not mounted.
        $subKey = "\(escapePowerShellString(trimLeadingBackslashes(subKey)))"
        $regName = "\(escapePowerShellString(valueName))"
        $expected = "\(escapePowerShellString(expected))"
        $users = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::Users, [Microsoft.Win32.RegistryView]::Registry64)
        try {
            foreach ($userProfile in Get-UserProfiles) {
                $key = $users.OpenSubKey("$($userProfile.Sid)\\$subKey")
                if ($null -eq $key) { continue }
                try {
                    $actual = $key.GetValue($regName)
                    if ($null -eq $actual) { continue }
                    if ($expected -eq '' -or "$actual" -eq $expected) { return $true }
                } finally { $key.Close() }
            }
        } finally { $users.Close() }
        return $false
        """
    }

    private func renderPerUserFileExists(relativePath: String) -> String {
        """
        # Per-user file under %LocalAppData% in any user profile on this PC.
        $relativePath = "\(escapePowerShellString(localAppDataRelative(relativePath)))"
        if ($relativePath -eq '' -or [System.IO.Path]::IsPathRooted($relativePath) -or $relativePath -match '(^|[\\/])\\.\\.([\\/]|$)') { return $false }
        foreach ($userProfile in Get-UserProfiles) {
            $candidate = Join-Path (Join-Path $userProfile.Path 'AppData\\Local') $relativePath
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $true }
        }
        return $false
        """
    }

    private func renderFileExists(path: String) -> String {
        """
        return (Test-Path -Path "\(escapePowerShellString(path))" -PathType Leaf)
        """
    }

    private func renderFileVersion(path: String, comparator: DetectionRule.Comparator, version: String) -> String {
        """
        $filePath = "\(escapePowerShellString(path))"
        if (-not (Test-Path -Path $filePath -PathType Leaf)) { return $false }
        $actualVersion = [Version](Get-Item $filePath).VersionInfo.FileVersion
        $requiredVersion = [Version]'\(escapeSingleQuoted(version))'
        return ($actualVersion \(comparatorOperator(comparator)) $requiredVersion)
        """
    }

    private func renderPowerShellCustom(script: String) -> String {
        """
        # BEGIN admin-authored custom PowerShell detection logic (provenance:
        # entered directly in the Configure step by the packaging admin; not
        # generated or verified by App Package Builder). The script below
        # must set $customResult to $true or $false.
        $customResult = $false
        \(script)
        # END admin-authored custom PowerShell detection logic
        return [bool]$customResult
        """
    }

    private func renderCombined(operator op: DetectionRule.LogicalOperator, rules: [DetectionRule]) -> String {
        guard !rules.isEmpty else { return "return $false" }
        var lines: [String] = []
        for (index, rule) in rules.enumerated() {
            lines.append("# Combined rule child \(index + 1) of \(rules.count) (\(op == .and ? "AND" : "OR"))")
            lines.append("$child\(index) = & {")
            lines.append(indent(renderRule(rule), by: 1))
            lines.append("}")
        }
        let names = (0..<rules.count).map { "$child\($0)" }
        let joinOperator = op == .and ? "-and" : "-or"
        lines.append("return (\(names.joined(separator: " \(joinOperator) ")))")
        return lines.joined(separator: "\n")
    }

    private func comparatorOperator(_ comparator: DetectionRule.Comparator) -> String {
        switch comparator {
        case .equals: return "-eq"
        case .greaterThanOrEqual: return "-ge"
        case .greaterThan: return "-gt"
        case .lessThanOrEqual: return "-le"
        case .lessThan: return "-lt"
        }
    }

    private func architectureCheckValue(_ architecture: WinGetPackageDetail.Architecture) -> String {
        switch architecture {
        case .x86: return "x86"
        case .x64: return "AMD64"
        case .arm64: return "ARM64"
        }
    }

    // MARK: - Helper functions emitted into the script

    /// Helper functions the rule tree needs, in dependency order. Emitted only
    /// when used so scripts for older rule types are unchanged.
    private func requiredHelpers(for rule: DetectionRule) -> [String] {
        var needsView = false, needsVersion = false, needsProfiles = false
        func walk(_ r: DetectionRule) {
            switch r {
            case .registryValue(let path, _, _), .registryValueInView(let path, _, _, _):
                if hklmTarget(path: path, requested: .both) != nil { needsView = true }
            case .uninstallDisplayVersion:
                needsView = true; needsVersion = true
            case .perUserRegistryValue, .perUserFileExists:
                needsView = true; needsProfiles = true
            case .combined(_, let children):
                children.forEach(walk)
            case .msiProductCode, .fileExists, .fileVersion, .powerShellCustom:
                break
            }
        }
        walk(rule)
        var helpers: [String] = []
        if needsView {
            helpers.append("""
            # Registry views are opened explicitly so results do not depend on
            # whether Intune launched 32-bit or 64-bit PowerShell.
            function Open-HklmView([string]$view) {
                $regView = if ($view -eq 'x86') { [Microsoft.Win32.RegistryView]::Registry32 } else { [Microsoft.Win32.RegistryView]::Registry64 }
                return [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $regView)
            }

            function Get-HklmValue([string]$SubKey, [string]$Name, [string]$View) {
                $base = Open-HklmView $View
                try {
                    $key = $base.OpenSubKey($SubKey)
                    if ($null -eq $key) { return $null }
                    try { return $key.GetValue($Name) } finally { $key.Close() }
                } finally { $base.Close() }
            }
            """)
        }
        if needsVersion {
            helpers.append("""
            # Parses the leading numeric part of a version string ("v1.2.3 (x64)" -> 1.2.3).
            function ConvertTo-DetectVersion([string]$text) {
                if ($text -match '^\\s*v?(\\d+(\\.\\d+){0,3})') {
                    $v = $Matches[1]
                    if ($v -notmatch '\\.') { $v = "$v.0" }
                    $parsed = $null
                    if ([Version]::TryParse($v, [ref]$parsed)) { return $parsed }
                }
                return $null
            }
            """)
        }
        if needsProfiles {
            helpers.append("""
            # Real user profiles (domain/local/AAD SIDs), from the ProfileList key.
            # System and service accounts (S-1-5-18/19/20) are skipped.
            function Get-UserProfiles {
                $base = Open-HklmView 'x64'
                try {
                    $list = $base.OpenSubKey('SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\ProfileList')
                    if ($null -eq $list) { return }
                    try {
                        foreach ($sid in $list.GetSubKeyNames()) {
                            if ($sid -notmatch '^S-1-(5-21|12-1)-') { continue }
                            $entry = $list.OpenSubKey($sid)
                            if ($null -eq $entry) { continue }
                            try {
                                $path = $entry.GetValue('ProfileImagePath')
                                if ($path) { [pscustomobject]@{ Sid = $sid; Path = [Environment]::ExpandEnvironmentVariables("$path") } }
                            } finally { $entry.Close() }
                        }
                    } finally { $list.Close() }
                } finally { $base.Close() }
            }
            """)
        }
        return helpers
    }

    /// For an HKLM path: the sub key and the views to read. `nil` for other hives.
    private func hklmTarget(path: String, requested: DetectionRule.RegistryView) -> (subKey: String, views: [String])? {
        let normalized = path.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "\\")
        let prefixes = ["Registry::HKEY_LOCAL_MACHINE\\", "HKEY_LOCAL_MACHINE\\", "HKLM:\\", "HKLM\\"]
        guard let prefix = prefixes.first(where: { normalized.range(of: $0, options: [.anchored, .caseInsensitive]) != nil }) else {
            return nil
        }
        var subKey = String(normalized.dropFirst(prefix.count))
        while subKey.hasSuffix("\\") { subKey.removeLast() }

        let wow = "SOFTWARE\\WOW6432Node\\"
        if subKey.range(of: wow, options: [.anchored, .caseInsensitive]) != nil {
            // An explicit WOW6432Node path names the 32-bit view.
            return ("SOFTWARE\\" + subKey.dropFirst(wow.count), ["x86"])
        }
        // Only HKLM\SOFTWARE is split into 32/64-bit views; other keys are shared.
        guard subKey.range(of: "SOFTWARE\\", options: [.anchored, .caseInsensitive]) != nil else {
            return (subKey, ["x64"])
        }
        switch requested {
        case .both: return (subKey, ["x64", "x86"])
        case .x64: return (subKey, ["x64"])
        case .x86: return (subKey, ["x86"])
        }
    }

    private func trimLeadingBackslashes(_ value: String) -> String {
        var result = value
        while result.hasPrefix("\\") { result.removeFirst() }
        return result
    }

    /// Accepts "%LocalAppData%\\X" as well as "X"; both mean `X` under AppData\Local.
    private func localAppDataRelative(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "\\")
        if let range = result.range(of: "%LocalAppData%", options: [.anchored, .caseInsensitive]) {
            result.removeSubrange(range)
        }
        return trimLeadingBackslashes(result)
    }

    // MARK: - Shared script scaffolding

    private func scriptPreamble(title: String) -> [String] {
        [
            "# \(title).ps1",
            "# Generated by App Package Builder. Noninteractive, 64-bit PowerShell,",
            "# safe to run unattended by a managed deployment tool (Intune /",
            "# Endpoint Central). Produces log output via Write-Output; documented",
            "# exit codes only (see below) — no user prompts, no GUI.",
            "$ErrorActionPreference = 'Stop'",
        ]
    }

    private func indent(_ text: String, by levels: Int) -> String {
        let prefix = String(repeating: "    ", count: levels)
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? String($0) : prefix + $0 }
            .joined(separator: "\n")
    }

    private func escapePowerShellString(_ value: String) -> String {
        // `$` too: inside a double-quoted PowerShell string `$(...)` and `$var` expand.
        value.replacingOccurrences(of: "`", with: "``")
            .replacingOccurrences(of: "$", with: "`$")
            .replacingOccurrences(of: "\"", with: "`\"")
    }

    private func escapeSingleQuoted(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }

    private func escapeComment(_ value: String) -> String {
        value.replacingOccurrences(of: "\n", with: " ")
    }
}
