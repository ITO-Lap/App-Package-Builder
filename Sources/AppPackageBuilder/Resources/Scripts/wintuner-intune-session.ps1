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
function RequireConnection {
    if (-not $script:connected) { throw 'Not connected to Intune. Sign in first.' }
    Update-TokenIfNeeded
}

# ---- Browser sign-in without MSAL's browser launcher ---------------------------
# WinTuner's own interactive sign-in (MSAL) refuses to open the browser on macOS
# with .NET 10 ("PlatformNotSupportedException: macOS 27.x") because it only knows
# the old "Darwin" OS description. So the browser step is done here (authorization
# code + PKCE on a loopback port) and the token is handed to WinTuner with -Token.
# Tokens last about an hour, so the refresh token is used to renew before each call.
$script:WtClientId = 'd5a8a406-3b1d-4069-91cc-d76acdd812fe'   # WinTuner's multi-tenant app
$script:WtScopes = 'https://graph.microsoft.com/DeviceManagementApps.ReadWrite.All https://graph.microsoft.com/DeviceManagementConfiguration.ReadWrite.All offline_access'
$script:auth = $null

function Get-AuthorityHost { if ($env:BPB_AUTHORITY_HOST) { $env:BPB_AUTHORITY_HOST.TrimEnd('/') } else { 'https://login.microsoftonline.com' } }

function ConvertTo-Base64Url([byte[]]$bytes) { [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_') }

function New-RandomToken([int]$byteCount) {
    $b = [byte[]]::new($byteCount)
    [Security.Cryptography.RandomNumberGenerator]::Fill($b)
    ConvertTo-Base64Url $b
}

function New-PkcePair {
    $verifier = New-RandomToken 32
    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes($verifier))
    @{ verifier = $verifier; challenge = ConvertTo-Base64Url $hash }
}

function Open-Browser([string]$url) {
    # The URL is a single argv element; nothing is passed through a shell.
    if ($IsMacOS) { & open $url }
    elseif ($IsWindows) { Start-Process $url }
    else { & xdg-open $url }
}

function Send-LoopbackResponse($stream, [int]$status, [string]$html) {
    $reason = switch ($status) { 200 { 'OK' } 404 { 'Not Found' } default { 'Bad Request' } }
    $body = [Text.Encoding]::UTF8.GetBytes($html)
    $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status $reason`r`nContent-Type: text/html; charset=utf-8`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
    $stream.Write($head, 0, $head.Length); $stream.Write($body, 0, $body.Length); $stream.Flush()
}

# Waits for the browser to hit the loopback redirect and returns its query parameters.
function Wait-LoopbackCallback([System.Net.Sockets.TcpListener]$listener, [int]$timeoutSec) {
    $deadline = [DateTime]::UtcNow.AddSeconds($timeoutSec)
    while ([DateTime]::UtcNow -lt $deadline) {
        if (-not $listener.Pending()) { Start-Sleep -Milliseconds 100; continue }
        $client = $listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream(); $stream.ReadTimeout = 5000
            $buf = [byte[]]::new(8192)
            $n = $stream.Read($buf, 0, $buf.Length)
            $first = ([Text.Encoding]::ASCII.GetString($buf, 0, $n) -split "`r?`n")[0]
            if ($first -notmatch '^GET\s+(\S+)\s+HTTP') { Send-LoopbackResponse $stream 400 'Bad request'; continue }
            $target = $Matches[1]
            $query = if ($target.Contains('?')) { $target.Substring($target.IndexOf('?') + 1) } else { '' }
            $params = @{}
            foreach ($pair in ($query -split '&')) {
                if (-not $pair) { continue }
                $kv = $pair -split '=', 2
                $params[[Uri]::UnescapeDataString($kv[0].Replace('+', ' '))] = if ($kv.Count -gt 1) { [Uri]::UnescapeDataString($kv[1].Replace('+', ' ')) } else { '' }
            }
            if (-not ($params.ContainsKey('code') -or $params.ContainsKey('error'))) { Send-LoopbackResponse $stream 404 'Not found'; continue }
            $ok = $params.ContainsKey('code')
            Send-LoopbackResponse $stream 200 ("<html><body style='font-family:sans-serif;padding:40px'><h2>$(if ($ok) { 'Signed in' } else { 'Sign-in failed' })</h2><p>$(if ($ok) { 'You can close this window and return to App Package Builder.' } else { 'Return to App Package Builder for details.' })</p></body></html>")
            return $params
        } finally { $client.Close() }
    }
    throw 'Sign-in timed out waiting for the browser.'
}

function Request-Token([string]$tenant, [hashtable]$body) {
    $uri = "$(Get-AuthorityHost)/$tenant/oauth2/v2.0/token"
    try {
        return Invoke-RestMethod -Method Post -Uri $uri -Body $body -ContentType 'application/x-www-form-urlencoded'
    } catch {
        $detail = "$($_.ErrorDetails.Message)"
        $parsed = $null
        if ($detail) { try { $parsed = $detail | ConvertFrom-Json } catch { $parsed = $null } }
        if ($parsed -and $parsed.error) { throw "$($parsed.error): $((("$($parsed.error_description)") -split "`n")[0].Trim())" }
        throw
    }
}

function Set-AuthState($tokenResponse, [string]$tenant, [string]$clientId) {
    $script:auth = @{
        tenant = $tenant; clientId = $clientId
        refresh = "$($tokenResponse.refresh_token)"
        expires = [DateTime]::UtcNow.AddSeconds([int]$tokenResponse.expires_in)
    }
}

function Invoke-BrowserSignIn([string]$tenantId, [string]$clientId, [string]$loginHint, [int]$timeoutSec = 170) {
    $tenant = if ($tenantId) { $tenantId } else { 'organizations' }
    $pkce = New-PkcePair
    $state = New-RandomToken 16
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try {
        $redirect = "http://localhost:$($listener.LocalEndpoint.Port)"
        $q = [ordered]@{
            client_id = $clientId; response_type = 'code'; redirect_uri = $redirect; response_mode = 'query'
            scope = $script:WtScopes; state = $state; code_challenge = $pkce.challenge; code_challenge_method = 'S256'
        }
        if ($loginHint) { $q['login_hint'] = $loginHint } else { $q['prompt'] = 'select_account' }
        $url = "$(Get-AuthorityHost)/$tenant/oauth2/v2.0/authorize?" + (($q.GetEnumerator() | ForEach-Object { "$($_.Key)=$([Uri]::EscapeDataString("$($_.Value)"))" }) -join '&')
        Log 'Opening Microsoft sign-in in your default browser...'
        Open-Browser $url
        $result = Wait-LoopbackCallback $listener $timeoutSec
    } finally { $listener.Stop() }
    if ($result.ContainsKey('error')) { throw "$($result['error']): $(("$($result['error_description'])" -split "`n")[0].Trim())" }
    if ($result['state'] -ne $state) { throw 'The sign-in response did not match this request (state mismatch). Press Connect and try again.' }
    $token = Request-Token $tenant @{
        grant_type = 'authorization_code'; client_id = $clientId; scope = $script:WtScopes
        code = $result['code']; redirect_uri = $redirect; code_verifier = $pkce.verifier
    }
    Set-AuthState $token $tenant $clientId
    $token
}

function Update-TokenIfNeeded {
    if (-not $script:auth) { return }
    if ([DateTime]::UtcNow -lt $script:auth.expires.AddMinutes(-5)) { return }
    if (-not $script:auth.refresh) { throw 'Your Microsoft sign-in expired. Sign in again.' }
    Log 'Refreshing Microsoft sign-in...'
    $token = Request-Token $script:auth.tenant @{
        grant_type = 'refresh_token'; client_id = $script:auth.clientId; scope = $script:WtScopes; refresh_token = $script:auth.refresh
    }
    Set-AuthState $token $script:auth.tenant $script:auth.clientId
    Connect-WtWinTuner -Token "$($token.access_token)" | Out-Null
}

function Invoke-Op([string]$op, $a) {
    switch ($op) {
        'ping' { return @{ pong = $true } }
        'connect' {
            $mode = Need $a 'mode'
            $p = @{}
            if ($a.tenantId) { $p['TenantId'] = "$($a.tenantId)" }
            if ($mode -eq 'interactive') {
                $username = Need $a 'username'
                # Optional: your own app registration, for tenants that block the default app.
                $clientId = if ($a.clientId) { "$($a.clientId)" } else { $script:WtClientId }
                if ($IsMacOS) {
                    # MSAL cannot open the browser on macOS (see above): sign in here.
                    $token = Invoke-BrowserSignIn "$($a.tenantId)" $clientId $username
                    Connect-WtWinTuner -Token "$($token.access_token)" | Out-Null
                    $script:connected = $true
                    return @{ connected = $true }
                }
                $p['Username'] = $username
                if ($a.clientId) { $p['ClientId'] = $clientId }
                # -Test makes WinTuner request a token now. Without it sign-in is lazy:
                # Connect "succeeds" without signing in and the first real call fails.
                $p['Test'] = $true
                Log 'Opening Microsoft sign-in (a browser window may appear)...'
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

# Tests dot-source this file to exercise the sign-in helpers without the request loop.
if ($env:BPB_WORKER_NO_LOOP -eq '1') { return }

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
