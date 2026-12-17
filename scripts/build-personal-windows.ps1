$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$envPath = Join-Path $projectRoot '.env.personal'
if (-not (Test-Path -LiteralPath $envPath)) { throw 'Run scripts/start-personal.ps1 first to configure the private server.' }
$domainLine = Get-Content -LiteralPath $envPath | Where-Object { $_ -match '^TAILNET_DOMAIN=' } | Select-Object -First 1
if (-not $domainLine) { throw 'TAILNET_DOMAIN is missing from .env.personal.' }
$domain = $domainLine.Substring('TAILNET_DOMAIN='.Length).Trim()
if (-not $domain.EndsWith('.ts.net', [StringComparison]::OrdinalIgnoreCase)) { throw 'TAILNET_DOMAIN must be the private HTTPS hostname assigned by Tailscale.' }
$flutter = Get-Command flutter -ErrorAction SilentlyContinue
if (-not $flutter) { throw 'Flutter is required to build the Windows app. Install Flutter and add it to PATH.' }
Push-Location (Join-Path $projectRoot 'client')
try {
    & $flutter.Source build windows --release "--dart-define=API_BASE_URL=https://$domain"
    if ($LASTEXITCODE -ne 0) { throw 'Flutter could not build the Daywell Windows app.' }
} finally { Pop-Location }
$releaseDirectory = Join-Path $projectRoot 'client\build\windows\x64\runner\Release'
Write-Host "Windows app: $releaseDirectory\daywell.exe"
Write-Host 'Keep the full Release folder together; the app uses DLL and data files beside the executable.'
