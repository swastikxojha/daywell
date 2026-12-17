$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

$tailscale = Get-Command tailscale -ErrorAction SilentlyContinue
if (-not $tailscale) {
    $tailscalePath = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
    if (Test-Path -LiteralPath $tailscalePath) { $tailscale = @{ Source = $tailscalePath } }
}

$pidPath = Join-Path $projectRoot 'runtime\daywell-api.pid'
if (Test-Path -LiteralPath $pidPath) {
    $appProcessId = 0
    if ([int]::TryParse((Get-Content -LiteralPath $pidPath -Raw).Trim(), [ref]$appProcessId)) {
        Stop-Process -Id $appProcessId -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $pidPath -Force -ErrorAction SilentlyContinue
}

if ($tailscale) {
    & $tailscale.Source serve --https=443 off
    if ($LASTEXITCODE -ne 0) { Write-Warning 'Daywell stopped, but Tailscale Serve could not be disabled.' }
}

Write-Host 'Daywell stopped. The local SQLite database was preserved.'
