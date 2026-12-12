$ErrorActionPreference = 'Stop'
$workspacePath = Split-Path -Parent $PSScriptRoot
$pythonPath = Join-Path $workspacePath '.venv\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $pythonPath)) {
    throw 'The project Python environment is missing. Install the backend dependencies first.'
}

function Test-FarmSetupBackend {
    try {
        $schema = Invoke-RestMethod -Uri 'http://127.0.0.1:8000/openapi.json' -TimeoutSec 3
        $parameters = $schema.paths.'/api/farmer/top3'.get.parameters.name
        if (($parameters -notcontains 'conditions_confirmed') -or ($parameters -notcontains 'water_reliability')) { return $false }
        $preflight = Invoke-WebRequest -UseBasicParsing -Uri 'http://127.0.0.1:8000/api/auth/login' -Method Options -TimeoutSec 3 `
            -Headers @{ Origin = 'http://localhost:5000'; 'Access-Control-Request-Method' = 'POST'; 'Access-Control-Request-Headers' = 'content-type' }
        return $preflight.Headers['Access-Control-Allow-Origin'] -eq 'http://localhost:5000'
    } catch { return $false }
}

if (Test-FarmSetupBackend) {
    Write-Host 'Updated local backend is already running on port 8000.'
    exit 0
}
if (Get-NetTCPConnection -LocalPort 8000 -State Listen -ErrorAction SilentlyContinue) {
    throw 'Port 8000 is already in use by another server. Stop that server before launching the updated backend.'
}
$logDirectory = Join-Path $env:TEMP 'govisense-local-backend'
New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
$previousCorsOrigins = $env:CORS_ORIGINS
try {
    # This applies only to the local child process, never the deployed backend.
    $env:CORS_ORIGINS = 'http://localhost:5000,http://127.0.0.1:5000,http://localhost:3000,http://127.0.0.1:3000,http://localhost:5173,http://127.0.0.1:5173,http://localhost:8443'
    $backendProcess = Start-Process -FilePath $pythonPath -WorkingDirectory $workspacePath `
    -ArgumentList @('-m', 'uvicorn', '--app-dir', 'src', 'govisense.api.main:app', '--host', '127.0.0.1', '--port', '8000') `
    -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput (Join-Path $logDirectory 'stdout.log') `
    -RedirectStandardError (Join-Path $logDirectory 'stderr.log')
} finally {
    $env:CORS_ORIGINS = $previousCorsOrigins
}
for ($attempt = 0; $attempt -lt 20; $attempt++) {
    if (Test-FarmSetupBackend) {
        Write-Host "Updated local backend ready on http://127.0.0.1:8000 (PID $($backendProcess.Id))."
        Write-Host "Logs: $logDirectory"
        exit 0
    }
    $backendProcess.Refresh()
    if ($backendProcess.HasExited) { throw "Backend startup failed. See $logDirectory\stderr.log" }
    Start-Sleep -Seconds 1
}
throw "Backend is still starting. Check $logDirectory\stderr.log before retrying."
