import Foundation

/// Generates an "Offline Deployment Kit" for bootstrapper packages that can't
/// be fully packaged on macOS (e.g. Visual Studio). The kit is plain text
/// files for a Windows admin to run; nothing here executes anything.
enum OfflineKitGenerator {

    struct File: Equatable {
        let name: String
        let content: String
    }

    /// Characters allowed in values interpolated into generated PowerShell.
    private static func isSafeToken(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isLetter || $0.isNumber || ".-_".contains($0) }
    }

    /// Returns the kit files, or `nil` if `packageId` has no offline profile.
    static func visualStudioKit(packageId: String, bootstrapperFileName: String, workloads: [String]) -> [File]? {
        guard BootstrapperInstallerProfile.isVisualStudio(packageId),
              isSafeToken(bootstrapperFileName),
              !workloads.isEmpty, workloads.allSatisfy(isSafeToken) else { return nil }

        let edition = packageId.split(separator: ".").last.map(String.init) ?? "Professional"
        let product = "Microsoft.VisualStudio.Product.\(edition)"
        let adds = workloads.map { "--add \($0)" }.joined(separator: " ")
        let workloadList = workloads.map { "'\($0)'" }.joined(separator: ", ")

        let build = """
        # Run on a Windows machine WITH internet access, as Administrator.
        # Creates the offline layout (tens of GB). Re-run to update it.
        param(
            [Parameter(Mandatory)][string]$LayoutPath,
            [string]$Language = 'en-US'
        )
        $ErrorActionPreference = 'Stop'
        $bootstrapper = Join-Path $PSScriptRoot '\(bootstrapperFileName)'
        if (-not (Test-Path $bootstrapper)) { throw "Place \(bootstrapperFileName) next to this script first." }
        $vsArgs = @('--layout', $LayoutPath, '--lang', $Language, '--includeRecommended') + (\(workloadList) | ForEach-Object { '--add', $_ })
        $p = Start-Process -FilePath $bootstrapper -ArgumentList $vsArgs -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "Layout creation failed with exit code $($p.ExitCode)" }
        Write-Host "Layout ready: $LayoutPath"
        """

        let install = """
        # Intune/ConfigMgr install command:
        #   powershell.exe -ExecutionPolicy Bypass -File Install-VSOffline.ps1 -LayoutPath "\\\\server\\share\\VSLayout"
        param([Parameter(Mandatory)][string]$LayoutPath)
        $ErrorActionPreference = 'Stop'
        $log = 'C:\\ProgramData\\AppPackageBuilder\\Logs'
        New-Item -ItemType Directory -Force -Path $log | Out-Null
        $setup = Join-Path $LayoutPath '\(bootstrapperFileName)'
        if (-not (Test-Path $setup)) { Write-Error "Layout not reachable: $setup"; exit 1 }
        $p = Start-Process -FilePath $setup -Wait -PassThru -ArgumentList @('--noWeb','--quiet','--wait','--norestart','--includeRecommended',\(adds.split(separator: " ").map { "'\($0)'" }.joined(separator: ",")))
        # 3010 = success, reboot required.
        if ($p.ExitCode -eq 3010) { exit 3010 }
        exit $p.ExitCode
        """

        let detect = """
        # Intune detection script: exit 0 + output = installed.
        $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\\Installer\\vswhere.exe'
        if (-not (Test-Path $vswhere)) { exit 1 }
        $found = & $vswhere -products \(product) -version '[18.0,19.0)' -property installationPath
        if ($found) { Write-Output $found; exit 0 }
        exit 1
        """

        let readme = """
        # Offline Deployment Kit: \(packageId)

        The .intunewin built by App Package Builder contains only Microsoft's small
        bootstrapper, which downloads Visual Studio at install time. Use this kit
        when endpoints can't (or shouldn't) download from Microsoft.

        1. On a Windows PC with internet: copy \(bootstrapperFileName) next to Build-VSLayout.ps1 and run
           `.\\Build-VSLayout.ps1 -LayoutPath D:\\VSLayout` (admin).
        2. Publish D:\\VSLayout to an internal location (file share, Azure Blob + SAS, or a ConfigMgr distribution point).
        3. Deploy Install-VSOffline.ps1 with `-LayoutPath <that location>` and use Detect-VS.ps1 as the detection rule.

        Workloads: \(workloads.joined(separator: ", ")). Edit the lists in the scripts to change them.
        Not tested on a live Windows machine by this tool: validate before production.
        """

        return [
            File(name: "Build-VSLayout.ps1", content: build),
            File(name: "Install-VSOffline.ps1", content: install),
            File(name: "Detect-VS.ps1", content: detect),
            File(name: "README.md", content: readme),
        ]
    }

    /// Writes the kit into `directory/OfflineKit`. Returns the written file URLs.
    @discardableResult
    static func write(_ files: [File], to directory: URL, fileManager: FileManager = .default) throws -> [URL] {
        let kitDirectory = directory.appendingPathComponent("OfflineKit", isDirectory: true)
        try fileManager.createDirectory(at: kitDirectory, withIntermediateDirectories: true)
        return try files.map { file in
            let url = kitDirectory.appendingPathComponent(file.name)
            try file.content.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }
}
