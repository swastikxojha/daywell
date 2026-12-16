$ErrorActionPreference = 'Stop'
$backendDir = $PSScriptRoot
Set-Location $backendDir
if (-not (Test-Path '.venv\Scripts\python.exe')) {
    py -3 -m venv .venv
}
& '.venv\Scripts\python.exe' -m pip install -r requirements.txt
if (-not (Test-Path '.env')) {
    $secret = & '.venv\Scripts\python.exe' -c "import secrets; print(secrets.token_urlsafe(48))"
    @("DAYWELL_SECRET=$secret", 'DAYWELL_DB=./daywell.db') | Set-Content -Encoding utf8 '.env'
    Write-Host 'Created backend/.env with a local signing key.'
}
& '.venv\Scripts\python.exe' -m uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
