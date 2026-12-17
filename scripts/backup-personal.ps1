$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

$compose = @('--env-file', '.env.personal', '-f', 'compose.personal.yaml')
$container = & docker compose @compose ps -q api
if ($LASTEXITCODE -ne 0 -or -not $container) {
    throw 'Daywell API is not running. Start it with scripts/start-personal.ps1 first.'
}

$backupDirectory = Join-Path $projectRoot 'backups'
New-Item -ItemType Directory -Path $backupDirectory -Force | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$fileName = "daywell-$stamp.db"
$containerFile = "/tmp/$fileName"
$backupPath = Join-Path $backupDirectory $fileName
$snapshotCode = "import sqlite3; source=sqlite3.connect('/data/daywell.db'); target=sqlite3.connect('$containerFile'); source.backup(target); target.close(); source.close()"

& docker compose @compose exec -T api python -c $snapshotCode
if ($LASTEXITCODE -ne 0) { throw 'Could not create a consistent SQLite snapshot.' }
& docker cp "${container}:$containerFile" $backupPath
if ($LASTEXITCODE -ne 0) { throw 'Could not copy the database snapshot to the backups folder.' }
& docker compose @compose exec -T api python -c "import os; os.remove('$containerFile')"
if ($LASTEXITCODE -ne 0) { Write-Warning 'The local backup succeeded, but its temporary container copy could not be removed.' }

Write-Host "Database backup saved to $backupPath"
Write-Host 'Copy this file to another device or drive; it is ignored by Git.'
