$ErrorActionPreference = 'Stop'
Start-Sleep -Seconds 30
& (Join-Path $PSScriptRoot 'start-personal.ps1')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
$appPath = Join-Path $env:LOCALAPPDATA 'Programs\Daywell\daywell.exe'
if (Test-Path -LiteralPath $appPath) { Start-Process -FilePath $appPath -WorkingDirectory (Split-Path -Parent $appPath) }
