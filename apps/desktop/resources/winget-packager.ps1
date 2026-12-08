# Cross-platform (macOS + Windows) bridge to the WinTuner PowerShell module.
# Ported from the Swift app's setup-winget-packager-macos.sh. Inputs come only
# from BPB_* environment variables (never interpolated into code), so package
# IDs and installer arguments cannot inject commands.
#   -Action check | install | update | package
param([Parameter(Mandatory)][ValidateSet('check', 'install', 'update', 'package')][string]$Action)

$ErrorActionPreference = 'Stop'
# Plain text output: no ANSI color codes in logs or error messages.
if ($PSStyle) { $PSStyle.OutputRendering = 'PlainText' }

# User-updated modules win over the bundled copy; both are visible to pwsh.
$sep = [IO.Path]::PathSeparator
$extra = @()
if ($env:BPB_USER_MODULES_DIR) { $extra += $env:BPB_USER_MODULES_DIR }
if ($env:BPB_RUNTIME_DIR -and (Test-Path (Join-Path $env:BPB_RUNTIME_DIR 'Modules'))) { $extra += (Join-Path $env:BPB_RUNTIME_DIR 'Modules') }
if ($extra.Count -gt 0) { $env:PSModulePath = (($extra -join $sep) + $sep + $env:PSModulePath) }

function Get-WinTunerModule { Get-Module -ListAvailable -Name WinTuner | Sort-Object Version -Descending | Select-Object -First 1 }

switch ($Action) {
    'check' {
        $wt = Get-WinTunerModule
        $os = if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') { 'windows' } elseif ($IsMacOS) { 'macos' } else { 'linux' }
        [pscustomobject]@{
            platform          = $os
            powershell        = $true
            powershellVersion = $PSVersionTable.PSVersion.ToString()
            winTuner          = [bool]$wt
            winTunerVersion   = if ($wt) { $wt.Version.ToString() } else { '' }
            ready             = [bool]$wt
        } | ConvertTo-Json -Compress
    }
    'install' {
        if (Get-WinTunerModule) { Write-Host 'WinTuner is already installed.'; break }
        Write-Host 'Installing WinTuner from PowerShell Gallery...'
        Install-Module -Name WinTuner -Repository PSGallery -Scope CurrentUser -Force -AllowClobber -AcceptLicense -ErrorAction Stop
        Write-Host 'WinTuner installed.'
    }
    'update' {
        if (-not (Get-WinTunerModule)) { throw 'WinTuner is missing. Install it first.' }
        if ($env:BPB_USER_MODULES_DIR -and $env:BPB_RUNTIME_DIR) {
            # The bundled copy is read-only inside the app; save the newer one beside it.
            New-Item -ItemType Directory -Force -Path $env:BPB_USER_MODULES_DIR | Out-Null
            Save-Module -Name WinTuner -Path $env:BPB_USER_MODULES_DIR -Repository PSGallery -AcceptLicense -Force -ErrorAction Stop
        } else {
            Update-Module -Name WinTuner -Force -ErrorAction Stop
        }
        Write-Host 'WinTuner updated successfully.'
    }
    'package' {
        Import-Module WinTuner -ErrorAction Stop
        $command = Get-Command New-WtWingetPackage -ErrorAction Stop
        New-Item -ItemType Directory -Force -Path $env:BPB_OUTPUT_DIR | Out-Null
        $params = @{
            PackageId        = $env:BPB_PACKAGE_ID
            PackageFolder    = $env:BPB_OUTPUT_DIR
            Architecture     = $env:BPB_ARCHITECTURE
            InstallerContext = $env:BPB_CONTEXT
        }
        if ($env:BPB_VERSION) { $params['Version'] = $env:BPB_VERSION }
        if ($env:BPB_LOCALE) { $params['Locale'] = $env:BPB_LOCALE }
        if ($env:BPB_INSTALLER_TYPE) {
            if ($command.Parameters.ContainsKey('PreferedInstaller')) { $params['PreferedInstaller'] = $env:BPB_INSTALLER_TYPE }
            elseif ($command.Parameters.ContainsKey('PreferredInstaller')) { $params['PreferredInstaller'] = $env:BPB_INSTALLER_TYPE }
            else { throw 'This WinTuner version does not expose a preferred-installer parameter.' }
        }
        if ($env:BPB_PACKAGE_SCRIPT -eq '1') {
            if ($command.Parameters.ContainsKey('PackageScript')) { $params['PackageScript'] = $true }
            else { throw 'This WinTuner version does not expose PackageScript.' }
        }
        if ($env:BPB_INSTALLER_ARGUMENTS) {
            if ($command.Parameters.ContainsKey('InstallerArguments')) { $params['InstallerArguments'] = $env:BPB_INSTALLER_ARGUMENTS }
            else { throw 'This WinTuner version does not expose InstallerArguments.' }
        }

        Write-Host "Resolving $($env:BPB_PACKAGE_ID) from WinGet..."
        try {
            New-WtWingetPackage @params
        } catch {
            # winget-pkgs prunes old versions of fast-moving apps, so a version
            # from a stale index can 404. Retry once with the latest published one.
            if ($params.ContainsKey('Version') -and "$($_.Exception.Message)" -match '404|Not Found') {
                Write-Host "NOTICE: Version $($params['Version']) of $($env:BPB_PACKAGE_ID) is no longer published in WinGet (404). Retrying with the latest available version."
                Write-Host 'BPB_VERSION_FALLBACK=1'
                $params.Remove('Version')
                New-WtWingetPackage @params
            } else { throw }
        }
        $resultDir = Join-Path $env:BPB_OUTPUT_DIR $env:BPB_PACKAGE_ID
        if (-not (Get-ChildItem -Path $resultDir -Filter '*.intunewin' -Recurse -ErrorAction SilentlyContinue)) {
            throw 'WinTuner finished but no .intunewin file was produced.'
        }
        Write-Host 'Package workflow completed.'
    }
}
