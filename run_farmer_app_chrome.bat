@echo off
echo ========================================================
echo   Launching GoviSense Mobile App in Chrome...
echo   Browser address: http://localhost:5000
echo ========================================================

set "FLUTTER_BAT=flutter"
if exist "C:\src\flutter\bin\flutter.bat" (
    set "FLUTTER_BAT=C:\src\flutter\bin\flutter.bat"
) else if exist "D:\flutter\bin\flutter.bat" (
    set "FLUTTER_BAT=D:\flutter\bin\flutter.bat"
)

cd /d "%~dp0mobile"
rem Use the origin allowed by the backend CORS policy. Random Flutter ports are blocked.
if /i "%~1"=="local" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\start_local_backend.ps1"
    if errorlevel 1 (
        echo Local backend startup failed. Review the error above.
        pause
        exit /b 1
    )
    "%FLUTTER_BAT%" run -d chrome --web-hostname=localhost --web-port=5000 --dart-define=API_ENV=local
    set "FLUTTER_EXIT=%ERRORLEVEL%"
    if not "%FLUTTER_EXIT%"=="0" (
        echo Flutter exited with code %FLUTTER_EXIT%.
        pause
    )
    exit /b %FLUTTER_EXIT%
)
"%FLUTTER_BAT%" run -d chrome --web-hostname=localhost --web-port=5000
pause
