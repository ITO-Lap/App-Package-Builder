import Foundation

enum DeploymentMode: String, CaseIterable, Identifiable, Codable {
    case newInstall
    case updateExisting
    var id: String { rawValue }
    var title: String {
        switch self {
        case .newInstall: return "New Install"
        case .updateExisting: return "Update Existing App"
        }
    }
}

/// Inputs for a WinGet *update* package. The currently-deployed version and
/// the Intune app name are metadata only; nothing here is sent to Intune.
struct WinGetUpdateSpec: Equatable {
    var packageId: String
    var appName: String
    var currentVersion: String?
    var targetVersion: String?
    var existingIntuneApp: String?
    var installIfMissing: Bool
    var timeoutMinutes: Int = 30
}

enum WinGetUpdateError: LocalizedError, Equatable {
    case invalidId(String)
    case invalidVersion(String)
    case invalidTimeout

    var errorDescription: String? {
        switch self {
        case .invalidId(let id): return "\"\(id)\" is not a valid WinGet package ID (expected Publisher.Package)."
        case .invalidVersion(let v): return "\"\(v)\" is not a valid version (letters, digits, . - _ + only)."
        case .invalidTimeout: return "Timeout must be between 1 and 240 minutes."
        }
    }
}

struct WinGetUpdateArtifacts: Equatable {
    struct File: Equatable { let name: String; let content: String }
    /// Files that go INSIDE the .intunewin (the update script).
    let packageFiles: [File]
    /// Files written next to the .intunewin (detection script, metadata, readme).
    let sideFiles: [File]
    let setupFileName: String
    let detectFileName: String
    let intuneWinBaseName: String
    let installCommand: String
    let uninstallCommand: String
    let detectionRecommendation: String
    let logPath: String
    let warnings: [String]
    let wingetCommand: String
}

/// Pure generator: no I/O, no shell. Every value interpolated into a script
/// is validated or reduced to a safe character set first.
enum WinGetUpdateGenerator {

    private static let versionPattern = #"^[0-9A-Za-z][0-9A-Za-z.\-_+]*$"#

    static func validate(_ spec: WinGetUpdateSpec) throws {
        guard WinGetManifestPath.isValidId(spec.packageId) else { throw WinGetUpdateError.invalidId(spec.packageId) }
        for v in [spec.currentVersion, spec.targetVersion] {
            if let v, !v.isEmpty, v.range(of: versionPattern, options: .regularExpression) == nil {
                throw WinGetUpdateError.invalidVersion(v)
            }
        }
        guard (1...240).contains(spec.timeoutMinutes) else { throw WinGetUpdateError.invalidTimeout }
    }

    static func safeName(_ s: String, fallback: String) -> String {
        let name = PackageOutputPathing.sanitizedFileNameComponent(s, fallback: fallback)
            .replacingOccurrences(of: #"-{2,}"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return name.isEmpty ? fallback : name
    }

    /// Escapes a value for a PowerShell single-quoted string.
    private static func psQuote(_ s: String) -> String {
        let cleaned = s.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }
        return String(String.UnicodeScalarView(cleaned)).replacingOccurrences(of: "'", with: "''")
    }

    static func generate(_ spec: WinGetUpdateSpec) throws -> WinGetUpdateArtifacts {
        try validate(spec)
        let target = spec.targetVersion?.trimmingCharacters(in: .whitespaces) ?? ""
        let name = safeName(spec.appName, fallback: safeName(spec.packageId, fallback: "App"))
        let versionPart = target.isEmpty ? "latest" : safeName(target, fallback: "latest")
        let base = "\(name)-Update-\(versionPart)"
        let setup = "\(base).ps1"
        let detect = "Detect-\(name)-Update.ps1"
        let logPath = "C:\\ProgramData\\AppPackageBuilder\\Logs\\\(name)-Update.log"
        let installCommand = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \".\\\(setup)\""
        let uninstallCommand = "cmd.exe /c exit 0"
        let commonFlags = "--exact --silent --accept-package-agreements --accept-source-agreements"
        let upgradeCmd = "winget upgrade --id \(spec.packageId) \(commonFlags)"
        let installCmd = "winget install --id \(spec.packageId) \(commonFlags)"
        let wingetCommand = spec.installIfMissing
            ? "\(upgradeCmd)   (if the app is missing: \(installCmd))"
            : upgradeCmd

        let script = updateScript(
            packageId: spec.packageId, appName: name, target: psQuote(target),
            installIfMissing: spec.installIfMissing, timeoutSeconds: spec.timeoutMinutes * 60
        )
        let detectScript = detectionScript(hint: psQuote(spec.appName.isEmpty ? name : spec.appName), minVersion: psQuote(target))

        var warnings: [String] = [
            "Relies on winget (App Installer) being installed and provisioned for SYSTEM. If it is missing the script fails with exit code 1 and logs why (\(logPath)). Not available by default on Windows Server / LTSC.",
            "Generated on macOS and not tested on Windows: validate the update, the detection rule and the SYSTEM context on a test device first."
        ]
        if target.isEmpty {
            warnings.append("Target version unknown: the detection script only checks that the app is present. Enter the target version or configure a custom detection rule.")
        }
        if !spec.installIfMissing {
            warnings.append("Update only: devices without the app are skipped (exit 0, logged). Assign this only to devices that already have the app, or enable \"If app is missing, install it\".")
        }
        if BootstrapperInstallerProfile.isVisualStudio(spec.packageId) {
            warnings.append("Visual Studio updates through winget upgrade the installed instance; confirm on a test device that workloads are preserved.")
        }

        let detection: String = target.isEmpty
            ? "Custom script detection (\(detect)): app present only — no target version known, so configure a custom rule."
            : "Custom script detection (\(detect)): installed version >= \(target) (registry, machine-wide). Avoid \"version equals \(target)\" because the app may self-update."

        let metadata = metadataJSON(
            spec: spec, mode: .updateExisting, target: target, setup: setup, detect: detect,
            installCommand: installCommand, uninstallCommand: uninstallCommand,
            detection: detection, logPath: logPath, warnings: warnings, intuneWin: "\(base).intunewin"
        )
        let readme = """
        Update package: \(spec.packageId)\(target.isEmpty ? "" : " -> \(target)")

        Intune Win32 app settings
          Install command:   \(installCommand)
          Uninstall command: \(uninstallCommand)   (no-op: this package only updates)
          Install behavior:  System
          Detection rule:    Custom script -> \(detect)
                             Run script as 32-bit process: No; enforce signature check: No
          Return codes:      0 success, 3010 soft reboot (add it), 1460 timed out, other = failed
          Log on device:     \(logPath)

        Behaviour: \(wingetCommand)
        Warnings:
        \(warnings.map { "  - \($0)" }.joined(separator: "\n"))
        """

        return WinGetUpdateArtifacts(
            packageFiles: [.init(name: setup, content: script)],
            sideFiles: [
                .init(name: detect, content: detectScript),
                .init(name: "\(base).metadata.json", content: metadata),
                .init(name: "\(base).README.txt", content: readme),
            ],
            setupFileName: setup,
            detectFileName: detect,
            intuneWinBaseName: base,
            installCommand: installCommand,
            uninstallCommand: uninstallCommand,
            detectionRecommendation: detection,
            logPath: logPath,
            warnings: warnings,
            wingetCommand: wingetCommand
        )
    }

    private static func metadataJSON(
        spec: WinGetUpdateSpec, mode: DeploymentMode, target: String, setup: String, detect: String,
        installCommand: String, uninstallCommand: String, detection: String, logPath: String,
        warnings: [String], intuneWin: String
    ) -> String {
        var dict: [String: Any] = [
            "deploymentMode": mode.rawValue,
            "packageId": spec.packageId,
            "appName": spec.appName,
            "targetVersion": target,
            "currentVersion": spec.currentVersion ?? "",
            "existingIntuneApp": spec.existingIntuneApp ?? "",
            "installIfMissing": spec.installIfMissing,
            "timeoutMinutes": spec.timeoutMinutes,
            "setupFile": setup,
            "detectionScript": detect,
            "intuneWinFile": intuneWin,
            "installCommand": installCommand,
            "uninstallCommand": uninstallCommand,
            "detectionRecommendation": detection,
            "logPath": logPath,
            "warnings": warnings,
            "windowsInstallationTested": false,
        ]
        dict["generatedAt"] = ISO8601DateFormatter().string(from: Date())
        let data = (try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: PowerShell templates

    private static func updateScript(packageId: String, appName: String, target: String,
                                     installIfMissing: Bool, timeoutSeconds: Int) -> String {
        #"""
# Generated by App Package Builder: WinGet update package. Runs non-interactively
# as SYSTEM (Intune). Exit codes: 0 updated / already latest / skipped, 3010 restart
# required, 1460 timed out, other non-zero = failed. Everything is logged.
[CmdletBinding()]
param(
    [string]$PackageId = '\#(packageId)',
    [string]$TargetVersion = '\#(target)',
    [bool]$InstallIfMissing = $\#(installIfMissing ? "true" : "false"),
    [int]$TimeoutSeconds = \#(timeoutSeconds)
)
$ErrorActionPreference = 'Stop'
$AppName = '\#(appName)'

# A 32-bit host (Intune's agent) sees a redirected Program Files and no WindowsApps;
# re-run in the 64-bit PowerShell and pass the exit code through.
if (-not [Environment]::Is64BitProcess -and [Environment]::Is64BitOperatingSystem) {
    $ps64 = Join-Path $env:WINDIR 'sysnative\WindowsPowerShell\v1.0\powershell.exe'
    & $ps64 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath -PackageId $PackageId -TargetVersion $TargetVersion -InstallIfMissing:$InstallIfMissing -TimeoutSeconds $TimeoutSeconds
    exit $LASTEXITCODE
}

$LogDir = Join-Path $env:ProgramData 'AppPackageBuilder\Logs'
$LogFile = Join-Path $LogDir "$AppName-Update.log"
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null

function Write-Log([string]$Message, [string]$Level = 'INFO') {
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
    Write-Output $line
}
function Finish([int]$Code, [string]$Why) {
    Write-Log "$Why (exit code $Code)" $(if ($Code -eq 0 -or $Code -eq 3010) { 'INFO' } else { 'ERROR' })
    exit $Code
}

function Resolve-WinGet {
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $root = Join-Path $env:ProgramW6432 'WindowsApps'
    $dirs = @(Get-ChildItem -Path $root -Directory -Filter 'Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch '_neutral_' -and (Test-Path (Join-Path $_.FullName 'winget.exe')) } |
        Sort-Object { try { [version](($_.Name -split '_')[1]) } catch { [version]'0.0' } } -Descending)
    if ($dirs.Count -gt 0) { return (Join-Path $dirs[0].FullName 'winget.exe') }
    return $null
}

function Invoke-WinGet([string[]]$WinGetArgs) {
    $out = [IO.Path]::GetTempFileName(); $err = [IO.Path]::GetTempFileName()
    try {
        Write-Log "winget $($WinGetArgs -join ' ')"
        $p = Start-Process -FilePath $script:WinGet -ArgumentList $WinGetArgs -WorkingDirectory (Split-Path $script:WinGet) -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
        $null = $p.Handle
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            try { & taskkill.exe /PID $p.Id /T /F | Out-Null } catch { }
            Write-Log "winget did not finish within $TimeoutSeconds s and was stopped." 'ERROR'
            return [pscustomobject]@{ ExitCode = 1460; Output = ''; TimedOut = $true }
        }
        $p.WaitForExit()
        $text = (@((Get-Content $out -Raw -ErrorAction SilentlyContinue), (Get-Content $err -Raw -ErrorAction SilentlyContinue)) | Where-Object { $_ }) -join "`n"
        foreach ($l in ($text -split "`r?`n")) { if ($l.Trim()) { Write-Log "  | $($l.TrimEnd())" } }
        return [pscustomobject]@{ ExitCode = [int]$p.ExitCode; Output = $text; TimedOut = $false }
    } finally { Remove-Item $out, $err -Force -ErrorAction SilentlyContinue }
}

# winget exit codes (HRESULTs as signed ints)
$NoApplicationsFound = -1978335212   # 0x8A150014
$NoApplicableUpgrade = -1978335189   # 0x8A15002B
$RebootCodes = @(3010, 1641, -1978334968, -1978334967)  # incl. 0x8A150108 / 0x8A150109

try {
    Write-Log "=== Update $PackageId (target: $(if ($TargetVersion) { $TargetVersion } else { 'latest' })) as $(try { [Security.Principal.WindowsIdentity]::GetCurrent().Name } catch { $env:USERNAME }) ==="
    $script:WinGet = Resolve-WinGet
    if (-not $script:WinGet) { Finish 1 'winget.exe was not found (App Installer is not installed or not provisioned for SYSTEM)' }
    Write-Log "Using $script:WinGet"

    $common = @('--exact', '--silent', '--disable-interactivity', '--accept-package-agreements', '--accept-source-agreements')
    $list = Invoke-WinGet (@('list', '--id', $PackageId, '--exact', '--accept-source-agreements'))
    if ($list.TimedOut) { Finish 1460 'Timed out while checking whether the app is installed' }
    $installed = ($list.ExitCode -eq 0)

    if ($installed) {
        Write-Log "$PackageId is installed; upgrading."
        $r = Invoke-WinGet (@('upgrade', '--id', $PackageId, '--source', 'winget') + $common)
    } elseif ($list.ExitCode -eq $NoApplicationsFound -or $list.Output -match 'No installed package found') {
        if (-not $InstallIfMissing) { Finish 0 "$PackageId is not installed and install-if-missing is off; nothing to update (skipped)" }
        Write-Log "$PackageId is not installed; installing."
        $r = Invoke-WinGet (@('install', '--id', $PackageId, '--source', 'winget', '--scope', 'machine') + $common)
    } else {
        Finish $list.ExitCode "winget list failed"
    }

    if ($r.TimedOut) { Finish 1460 'Timed out' }
    $c = $r.ExitCode
    if ($c -eq 0) { Finish 0 'Update/install completed' }
    if ($c -eq $NoApplicableUpgrade) { Finish 0 'Already on the latest version' }
    if ($RebootCodes -contains $c) { Finish 3010 'Completed; a restart is required' }
    Finish $(if ($c -ne 0) { $c } else { 1 }) 'winget reported a failure'
} catch {
    Write-Log "Unhandled error: $($_.Exception.Message)" 'ERROR'
    exit 1
}
"""#
    }

    private static func detectionScript(hint: String, minVersion: String) -> String {
        #"""
# Generated by App Package Builder. Intune custom detection: exit 0 AND output = detected.
# Machine-wide (HKLM uninstall keys), no dependency on winget or a user profile.
$DisplayNameHint = '\#(hint)'
$MinVersion = '\#(minVersion)'
$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
$pattern = '*' + [WildcardPattern]::Escape($DisplayNameHint) + '*'
$hits = @(Get-ItemProperty -Path $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and $_.DisplayName -like $pattern })

function ConvertTo-Ver([string]$s) {
    if ($s -match '^\d+(\.\d+){0,3}') { return [version]$Matches[0] }
    return $null
}
foreach ($h in $hits) {
    if (-not $MinVersion) { Write-Output "Detected: $($h.DisplayName) $($h.DisplayVersion)"; exit 0 }
    $have = ConvertTo-Ver $h.DisplayVersion
    $need = ConvertTo-Ver $MinVersion
    if ($null -eq $have -or $null -eq $need) { Write-Output "Detected (version not comparable): $($h.DisplayName) $($h.DisplayVersion)"; exit 0 }
    if ($have -ge $need) { Write-Output "Detected: $($h.DisplayName) $($h.DisplayVersion) >= $MinVersion"; exit 0 }
}
exit 1
"""#
    }
}
