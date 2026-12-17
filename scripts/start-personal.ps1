$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

$tailscale = Get-Command tailscale -ErrorAction SilentlyContinue
if (-not $tailscale) {
    $tailscalePath = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
    if (Test-Path -LiteralPath $tailscalePath) {
        $tailscale = @{ Source = $tailscalePath }
    } else {
        throw 'Tailscale CLI was not found. Install Tailscale, sign this computer in, then reopen PowerShell.'
    }
}

$statusText = & $tailscale.Source status --json
if ($LASTEXITCODE -ne 0) {
    throw 'Tailscale is not connected. Open Tailscale and sign this computer in first.'
}
$status = $statusText | ConvertFrom-Json
$domain = ([string]$status.Self.DNSName).TrimEnd('.')
if ([string]::IsNullOrWhiteSpace($domain) -or -not $domain.EndsWith('.ts.net', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Could not read the Tailscale HTTPS hostname. Enable MagicDNS and HTTPS certificates in the Tailscale admin console.'
}

$envPath = Join-Path $projectRoot '.env.personal'
if (-not (Test-Path -LiteralPath $envPath)) {
    Copy-Item -LiteralPath (Join-Path $projectRoot '.env.personal.example') -Destination $envPath
}

$lines = [System.Collections.Generic.List[string]]::new()
$lines.AddRange([string[]](Get-Content -LiteralPath $envPath))
function Set-EnvValue([string]$Name, [string]$Value) {
    $pattern = '^' + [regex]::Escape($Name) + '='
    $index = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match $pattern) { $index = $i; break }
    }
    $entry = "$Name=$Value"
    if ($index -ge 0) { $lines[$index] = $entry } else { $lines.Add($entry) }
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
foreach ($line in $lines) {
    if ($line -match '^([^#=]+)=(.*)$') { $envValues[$matches[1]] = $matches[2] }
}
if (-not $envValues['SMTP_HOST'] -or $envValues['SMTP_HOST'] -eq 'smtp.example.com' -or
    -not $envValues['SMTP_USER'] -or $envValues['SMTP_USER'] -eq 'mailer@example.com' -or
    -not $envValues['SMTP_PASSWORD'] -or $envValues['SMTP_PASSWORD'] -eq 'replace-with-mail-provider-password' -or
    -not $envValues['SMTP_FROM'] -or $envValues['SMTP_FROM'] -eq 'Daywell <mailer@example.com>') {
    Write-Warning "SMTP is not fully configured in $envPath. Daywell can start, but account verification and password recovery won't work until you add a working SMTP password and sender settings."
}

& docker info *> $null
if ($LASTEXITCODE -ne 0) {
    throw 'Docker Desktop is not running. Start Docker Desktop and run this script again.'
}

& docker compose --env-file $envPath -f compose.personal.yaml up --build -d
if ($LASTEXITCODE -ne 0) { throw 'Daywell failed to start. Review the Docker output above.' }

& $tailscale.Source serve --bg 8080
if ($LASTEXITCODE -ne 0) {
    throw 'Daywell is running locally, but Tailscale Serve could not be enabled. Enable HTTPS certificates for your tailnet, then run this script again.'
}

$healthy = $false
for ($attempt = 0; $attempt -lt 30; $attempt++) {
    try {
        $result = Invoke-RestMethod -Uri "https://$domain/health" -TimeoutSec 8
        if ($result.status -eq 'ok') { $healthy = $true; break }
    } catch {
        Start-Sleep -Seconds 2
    }
}
if (-not $healthy) {
    throw "The app started but its HTTPS health check failed. Review 'docker compose --env-file .env.personal -f compose.personal.yaml logs'."
}

Write-Host "Daywell is available privately at https://$domain"
Write-Host "Health check passed: https://$domain/health"
Write-Host 'Install Tailscale and sign in on each device that should access this planner.'
Write-Host 'Keep this computer awake and online for syncing. Android alarms already synced to the phone can ring offline.'
