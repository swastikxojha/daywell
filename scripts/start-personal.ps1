$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

$tailscale = Get-Command tailscale -ErrorAction SilentlyContinue
if (-not $tailscale) {
    $tailscalePath = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
    if (Test-Path -LiteralPath $tailscalePath) { $tailscale = @{ Source = $tailscalePath } }
    else { throw 'Tailscale CLI was not found. Install Tailscale and sign in on this computer.' }
}
$statusText = & $tailscale.Source status --json
if ($LASTEXITCODE -ne 0) { throw 'Tailscale is not connected. Sign in to the same tailnet used by your phone.' }
$status = $statusText | ConvertFrom-Json
$domain = ([string]$status.Self.DNSName).TrimEnd('.')
if ([string]::IsNullOrWhiteSpace($domain) -or -not $domain.EndsWith('.ts.net', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Could not read the Tailscale HTTPS hostname. Enable MagicDNS and HTTPS certificates in the Tailscale admin console.'
}

$envPath = Join-Path $projectRoot '.env.personal'
if (-not (Test-Path -LiteralPath $envPath)) { Copy-Item (Join-Path $projectRoot '.env.personal.example') $envPath }
$lines = [System.Collections.Generic.List[string]]::new()
$lines.AddRange([string[]](Get-Content -LiteralPath $envPath))
function Set-EnvValue([string]$Name, [string]$Value) {
    $pattern = '^' + [regex]::Escape($Name) + '='
    $index = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match $pattern) { $index = $i; break } }
    if ($index -ge 0) { $lines[$index] = "$Name=$Value" } else { $lines.Add("$Name=$Value") }
}
Set-EnvValue 'TAILNET_DOMAIN' $domain
Set-EnvValue 'DAYWELL_CORS_ORIGINS' "https://$domain"
$secretLine = $lines | Where-Object { $_ -match '^DAYWELL_SECRET=' } | Select-Object -First 1
if (-not $secretLine -or $secretLine -match 'replace-with-a-random-secret') {
    $secretBytes = [byte[]]::new(32)
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($secretBytes) } finally { $rng.Dispose() }
    Set-EnvValue 'DAYWELL_SECRET' ([Convert]::ToHexString($secretBytes).ToLowerInvariant())
}
Set-Content -LiteralPath $envPath -Value $lines -Encoding utf8
$envValues = @{}
foreach ($line in $lines) { if ($line -match '^([^#=]+)=(.*)$') { $envValues[$matches[1]] = $matches[2] } }
if (-not $envValues['DAYWELL_SECRET'] -or $envValues['DAYWELL_SECRET'].Length -lt 32) { throw 'DAYWELL_SECRET must contain at least 32 characters in .env.personal.' }

$python = Join-Path $projectRoot 'backend\.venv\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $python)) {
    $pyLauncher = Get-Command py -ErrorAction SilentlyContinue
    if ($pyLauncher) { & $pyLauncher.Source -3 -m venv (Join-Path $projectRoot 'backend\.venv') }
    else {
        $pythonCommand = Get-Command python -ErrorAction SilentlyContinue
        if (-not $pythonCommand) { throw 'Python 3.11 or newer is required to run the sync service.' }
        & $pythonCommand.Source -m venv (Join-Path $projectRoot 'backend\.venv')
    }
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the Python environment.' }
}
$requirementsPath = Join-Path $projectRoot 'backend\requirements.txt'
$requirementsMarker = Join-Path $projectRoot 'backend\.venv\.daywell-requirements.sha256'
$requirementsHash = (Get-FileHash -LiteralPath $requirementsPath -Algorithm SHA256).Hash
if (-not (Test-Path -LiteralPath $requirementsMarker) -or (Get-Content -LiteralPath $requirementsMarker -Raw).Trim() -ne $requirementsHash) {
    & $python -m pip install --disable-pip-version-check -r $requirementsPath
    if ($LASTEXITCODE -ne 0) { throw 'Could not install the Python service requirements.' }
    Set-Content -LiteralPath $requirementsMarker -Value $requirementsHash -NoNewline
}

$runtimeDirectory = Join-Path $projectRoot 'runtime'
$logDirectory = Join-Path $runtimeDirectory 'logs'
New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
$pidPath = Join-Path $runtimeDirectory 'daywell-api.pid'
$localHealth = 'http://127.0.0.1:8000/health'
$alreadyRunning = $false
if (Test-Path -LiteralPath $pidPath) {
    $existingPid = 0
    if ([int]::TryParse((Get-Content -LiteralPath $pidPath -Raw).Trim(), [ref]$existingPid)) {
        $existingProcess = Get-Process -Id $existingPid -ErrorAction SilentlyContinue
        if ($existingProcess) {
            try { if ((Invoke-RestMethod -Uri $localHealth -TimeoutSec 2).status -eq 'ok') { $alreadyRunning = $true } }
            catch { Stop-Process -Id $existingPid -Force -ErrorAction SilentlyContinue }
        }
    }
}

if (-not $alreadyRunning) {
    $env:APP_ENV = 'development'
    $env:SMTP_HOST = ''
    $env:DAYWELL_SECRET = $envValues['DAYWELL_SECRET']
    $env:DAYWELL_DB = Join-Path $projectRoot 'backend\daywell.db'
    $env:DAYWELL_CORS_ORIGINS = "https://$domain"
    Remove-Item Env:DAYWELL_WEB_DIR -ErrorAction SilentlyContinue
    $server = Start-Process -FilePath $python -ArgumentList @('-m','uvicorn','app.main:app','--host','127.0.0.1','--port','8000') -WorkingDirectory (Join-Path $projectRoot 'backend') -RedirectStandardOutput (Join-Path $logDirectory 'api.log') -RedirectStandardError (Join-Path $logDirectory 'api-error.log') -PassThru -WindowStyle Hidden
    Set-Content -LiteralPath $pidPath -Value $server.Id -NoNewline
}

& $tailscale.Source serve --bg 8000
if ($LASTEXITCODE -ne 0) { throw 'The Python service started, but Tailscale Serve could not be configured. Check Tailscale HTTPS certificates.' }

$healthy = $false
for ($attempt = 0; $attempt -lt 30; $attempt++) {
    try {
        $result = Invoke-RestMethod -Uri "https://$domain/health" -TimeoutSec 8
        if ($result.status -eq 'ok') { $healthy = $true; break }
    } catch { Start-Sleep -Seconds 2 }
}
if (-not $healthy) { throw 'The service did not pass its HTTPS health check. Review runtime\logs\api-error.log.' }

Write-Host "Daywell sync service is running at https://$domain"
Write-Host 'The Windows and Android apps connect to this private address. Docker is not used.'
Write-Host 'Keep this computer awake and online for syncing.'
