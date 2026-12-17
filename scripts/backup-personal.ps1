$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$databasePath = Join-Path $projectRoot 'backend\daywell.db'
if (-not (Test-Path -LiteralPath $databasePath)) { throw 'The local Daywell database does not exist yet. Start Daywell first.' }
$python = Join-Path $projectRoot 'backend\.venv\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $python)) { throw 'The Python environment was not found. Start Daywell first.' }
$backupDirectory = Join-Path $projectRoot 'backups'
New-Item -ItemType Directory -Path $backupDirectory -Force | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupPath = Join-Path $backupDirectory "daywell-$stamp.db"
$snapshotCode = "import sqlite3; source=sqlite3.connect(r'$databasePath'); target=sqlite3.connect(r'$backupPath'); source.backup(target); target.close(); source.close()"
& $python -c $snapshotCode
if ($LASTEXITCODE -ne 0) { throw 'Could not create a consistent SQLite snapshot.' }
Write-Host "Database backup saved to $backupPath"
Write-Host 'Copy this file to another device or drive; it is ignored by Git.'
