param(
    [switch]$Release
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$envPath = Join-Path $projectRoot '.env.personal'
if (-not (Test-Path -LiteralPath $envPath)) {
    throw 'Run scripts/start-personal.ps1 first so the private hostname is written to .env.personal.'
}

$domainLine = Get-Content -LiteralPath $envPath | Where-Object { $_ -match '^TAILNET_DOMAIN=' } | Select-Object -First 1
if (-not $domainLine) { throw 'TAILNET_DOMAIN is missing from .env.personal.' }
$domain = $domainLine.Substring('TAILNET_DOMAIN='.Length).Trim()
if (-not $domain.EndsWith('.ts.net', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'TAILNET_DOMAIN must be the HTTPS hostname shown by Tailscale Serve.'
}

Set-Location (Join-Path $projectRoot 'client')
$buildType = if ($Release) { '--release' } else { '--debug' }
& flutter build apk $buildType "--dart-define=API_BASE_URL=https://$domain"
if ($LASTEXITCODE -ne 0) { throw 'Flutter could not build the Android APK.' }

$variant = if ($Release) { 'release' } else { 'debug' }
Write-Host "APK: client/build/app/outputs/flutter-apk/app-$variant.apk"
Write-Host 'The phone must have Tailscale connected to sync with this private host.'
