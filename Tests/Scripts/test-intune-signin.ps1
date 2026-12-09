# Exercises the worker's browser sign-in against a fake browser and a fake
# Microsoft token endpoint on localhost. No network, no tenant.
#   pwsh -File test-intune-signin.ps1 <path to wintuner-intune-session.ps1>
param([Parameter(Mandatory)][string]$Worker)
$ErrorActionPreference = 'Stop'
$env:BPB_WORKER_NO_LOOP = '1'

# ---- fake token endpoint -------------------------------------------------------
$free = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0); $free.Start()
$port = $free.LocalEndpoint.Port; $free.Stop()
$env:BPB_AUTHORITY_HOST = "http://127.0.0.1:$port"
$seen = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$serverJob = Start-ThreadJob -ArgumentList $port, $seen -ScriptBlock {
    param($port, $seen)
    $l = [System.Net.HttpListener]::new(); $l.Prefixes.Add("http://127.0.0.1:$port/"); $l.Start()
    while ($true) {
        $ctx = $l.GetContext()
        $body = [IO.StreamReader]::new($ctx.Request.InputStream).ReadToEnd()
        $seen.Enqueue($body)
        if ($body -match 'client_id=badclient') {
            $json = '{"error":"invalid_client","error_description":"AADSTS7000215: Invalid client secret provided.\r\nTrace ID: abc"}'; $ctx.Response.StatusCode = 400
        } elseif ($body -match 'grant_type=refresh_token') {
            $json = '{"access_token":"AT2","refresh_token":"RT2","expires_in":3600}'
        } else {
            $json = '{"access_token":"AT1","refresh_token":"RT1","expires_in":3600}'
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        $ctx.Response.ContentType = 'application/json'; $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length); $ctx.Response.Close()
    }
}

# Wait until the fake server accepts connections.
$ready = $false
for ($i = 0; $i -lt 100 -and -not $ready; $i++) {
    try { $c = [System.Net.Sockets.TcpClient]::new('127.0.0.1', $port); $c.Close(); $ready = $true } catch { Start-Sleep -Milliseconds 100 }
}
if (-not $ready) { Receive-Job $serverJob -ErrorAction Continue; throw 'fake token server did not start' }
# The readiness probe sent no HTTP; drop whatever it logged.
$drain = ''; while ($seen.TryDequeue([ref]$drain)) { }

. $Worker
$script:failures = 0
function Check([bool]$ok, [string]$name) { if ($ok) { "ok   - $name" } else { "FAIL - $name"; $script:failures++ } }
function Log([string]$m) { }   # the worker's Log writes protocol JSON; not needed here

# ---- fake browser: reads the authorize URL, calls the loopback redirect --------
$script:browserMode = 'ok'
$script:lastAuthUrl = ''
function Open-Browser([string]$url) {
    $script:lastAuthUrl = $url
    $q = [Uri]::new($url).Query.TrimStart('?') -split '&' | ForEach-Object { $kv = $_ -split '=', 2; @{ k = $kv[0]; v = [Uri]::UnescapeDataString($kv[1]) } }
    $get = { param($n) ($q | Where-Object { $_.k -eq $n }).v }
    $redirect = & $get 'redirect_uri'; $state = & $get 'state'
    $target = switch ($script:browserMode) {
        'ok'       { "$redirect/?code=thecode&state=$state" }
        'denied'   { "$redirect/?error=invalid_request&error_description=AADSTS65001%3A+The+user+has+not+consented&state=$state" }
        'badstate' { "$redirect/?code=thecode&state=WRONG" }
    }
    $null = Start-ThreadJob -ArgumentList $target -ScriptBlock { param($t) Start-Sleep -Milliseconds 300; try { Invoke-WebRequest -Uri $t -TimeoutSec 10 | Out-Null } catch { } }
}

# 1. happy path
$script:browserMode = 'ok'
$token = Invoke-BrowserSignIn 'contoso.com' 'my-client' 'me@contoso.com' 20
Check ($token.access_token -eq 'AT1') 'returns the access token'
Check ($script:auth.refresh -eq 'RT1') 'keeps the refresh token'
$authQuery = [Uri]::new($script:lastAuthUrl).Query
Check ($authQuery -match 'login_hint=me%40contoso.com') 'passes the username as login_hint'
Check ($authQuery -match 'code_challenge_method=S256') 'uses PKCE S256'
Check ($script:lastAuthUrl -like "$($env:BPB_AUTHORITY_HOST)/contoso.com/oauth2/v2.0/authorize*") 'targets the given tenant'
$tokenRequest = ''; $null = $seen.TryDequeue([ref]$tokenRequest)
Check ($tokenRequest -match 'grant_type=authorization_code' -and $tokenRequest -match 'code=thecode' -and $tokenRequest -match 'client_id=my-client') 'exchanges the code with the right client'
$verifier = [regex]::Match($tokenRequest, 'code_verifier=([^&]+)').Groups[1].Value
$expectChallenge = ConvertTo-Base64Url ([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes($verifier)))
$sentChallenge = [Uri]::UnescapeDataString([regex]::Match($authQuery, 'code_challenge=([^&]+)').Groups[1].Value)
Check ($expectChallenge -eq $sentChallenge) 'PKCE verifier matches the challenge'

# 2. consent error from the browser redirect
$script:browserMode = 'denied'
try { Invoke-BrowserSignIn '' 'my-client' 'me@contoso.com' 20 | Out-Null; Check $false 'consent error throws' }
catch { Check ("$($_.Exception.Message)" -match 'AADSTS65001') 'surfaces the AADSTS error from the redirect' }

# 3. state mismatch is rejected
$script:browserMode = 'badstate'
try { Invoke-BrowserSignIn '' 'my-client' '' 20 | Out-Null; Check $false 'state mismatch throws' }
catch { Check ("$($_.Exception.Message)" -match 'state mismatch') 'rejects a mismatched state' }

# 4. token endpoint error keeps the first line only
try { Request-Token 'contoso.com' @{ grant_type = 'authorization_code'; client_id = 'badclient' } | Out-Null; Check $false 'token error throws' }
catch { Check ("$($_.Exception.Message)" -eq 'invalid_client: AADSTS7000215: Invalid client secret provided.') 'token errors are readable (one line)' }

# 5. refresh before expiry
$script:connectedWith = ''
function Connect-WtWinTuner { param($Token) $script:connectedWith = $Token }
$script:auth = @{ tenant = 'contoso.com'; clientId = 'my-client'; refresh = 'RT1'; expires = [DateTime]::UtcNow.AddMinutes(-1) }
Update-TokenIfNeeded
Check ($script:connectedWith -eq 'AT2') 'refreshes the token and reconnects WinTuner'
Check ($script:auth.refresh -eq 'RT2') 'stores the new refresh token'
$script:connectedWith = ''
Update-TokenIfNeeded
Check ($script:connectedWith -eq '') 'does not refresh a fresh token'

$result = if ($script:failures -gt 0) { "$($script:failures) FAILED" } else { 'ALL PASSED' }
$result
# Hard exit: the fake server thread is blocked in GetContext() and cannot be stopped cleanly.
[Console]::Out.Flush()
[Environment]::Exit([int]($script:failures -gt 0))
