# Long-lived WinTuner worker. Reads one JSON request per stdin line:
#   {"id":"1","op":"connect","args":{...}}
# and writes one JSON line per event to stdout:
#   {"id":"1","type":"log","message":"..."}  /  {"id":"1","type":"result","ok":true,"data":...}
# WinTuner's sign-in only lives inside this process, so the app keeps it running.
# The process exits when stdin closes. Secrets are never echoed or logged.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Import-Module WinTuner -ErrorAction Stop

$script:connected = $false
$script:reqId = ''

function Send([hashtable]$o) {
    [Console]::Out.WriteLine(($o | ConvertTo-Json -Compress -Depth 6))
    [Console]::Out.Flush()
}
function Log([string]$m) { Send @{ id = $script:reqId; type = 'log'; message = $m } }
function Need($a, [string]$k) {
    $v = $a.$k
    if ($null -eq $v -or "$v".Trim() -eq '') { throw "Missing argument: $k" }
    "$v"
}
function RequireConnection { if (-not $script:connected) { throw 'Not connected to Intune. Sign in first.' } }

function Invoke-Op([string]$op, $a) {
    switch ($op) {
        'ping' { return @{ pong = $true } }
        'connect' {
            $mode = Need $a 'mode'
            $p = @{}
            if ($a.tenantId) { $p['TenantId'] = "$($a.tenantId)" }
            if ($mode -eq 'interactive') {
                $p['Username'] = Need $a 'username'
                # Optional: your own app registration, for tenants that block the default app.
                if ($a.clientId) { $p['ClientId'] = "$($a.clientId)" }
                # -Test makes WinTuner request a token now. Without it sign-in is lazy:
                # Connect "succeeds" without signing in and the first real call fails.
                $p['Test'] = $true
                if ($IsMacOS) {
                    $p['NoBroker'] = $true   # the Windows broker does not exist on macOS
                    Log 'Opening Microsoft sign-in in the default browser...'
                } else {
                    Log 'Opening Microsoft sign-in (a browser window may appear)...'
                }
            } elseif ($mode -eq 'secret') {
                $p['ClientId'] = Need $a 'clientId'
                $p['ClientSecret'] = Need $a 'clientSecret'
                $p['Test'] = $true
                Log 'Signing in with the app registration...'
            } else { throw "Unknown connect mode: $mode" }
            Connect-WtWinTuner @p | Out-Null
            $script:connected = $true
            return @{ connected = $true }
        }
        'listApps' {
            RequireConnection
            $p = @{}
            if ($a.updatesOnly -eq $true) { $p['Update'] = $true }
            if ($a.nameContains) { $p['NameContains'] = "$($a.nameContains)" }
            Log 'Loading WinTuner-managed apps from Intune...'
            $apps = @(Get-WtWin32Apps @p | ForEach-Object {
                @{
                    graphId = "$($_.GraphId)"; packageId = "$($_.PackageId)"; name = "$($_.Name)"
                    currentVersion = "$($_.CurrentVersion)"; latestVersion = "$($_.LatestVersion)"
                    updateAvailable = [bool]$_.IsUpdateAvailable; assigned = [bool]$_.IsAssigned
                    architecture = "$($_.Architecture)"; context = "$($_.InstallerContext)"
                }
            })
            return @{ apps = $apps }
        }
        'deploy' {
            RequireConnection
            $p = @{
                PackageId = Need $a 'packageId'; Version = Need $a 'version'
                RootPackageFolder = Need $a 'rootFolder'
            }
            if ($a.graphId) { $p['GraphId'] = "$($a.graphId)"; $p['KeepAssignments'] = $true }
            Log "Uploading $($p.PackageId) $($p.Version) to Intune..."
            $r = Deploy-WtWin32App @p
            return @{ appId = "$($r.Id)"; name = "$($r.DisplayName)" }
        }
        default { throw "Unknown operation: $op" }
    }
}

while ($null -ne ($line = [Console]::In.ReadLine())) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    try { $req = $line | ConvertFrom-Json } catch {
        Send @{ id = ''; type = 'result'; ok = $false; error = 'Invalid request JSON.' }; continue
    }
    $script:reqId = "$($req.id)"
    try {
        $data = Invoke-Op "$($req.op)" $req.args
        Send @{ id = $script:reqId; type = 'result'; ok = $true; data = $data }
    } catch {
        $msg = "$($_.Exception.Message)"
        if ($req.args.clientSecret) { $msg = $msg.Replace("$($req.args.clientSecret)", '***') }
        Send @{ id = $script:reqId; type = 'result'; ok = $false; error = $msg }
    }
}
