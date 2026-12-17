$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

& docker compose --env-file .env.personal -f compose.personal.yaml down
if ($LASTEXITCODE -ne 0) { throw 'Could not stop the Daywell containers.' }
& tailscale serve --https=443 off
if ($LASTEXITCODE -ne 0) { Write-Warning 'The app containers stopped, but Tailscale Serve could not be disabled.' }
Write-Host 'Daywell stopped. The planner database volume was preserved.'
