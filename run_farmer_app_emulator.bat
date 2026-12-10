@echo off
setlocal enabledelayedexpansion
echo ========================================================
echo   GoviSense Farmer Mobile App - Emulator Launcher
echo ========================================================

set "EMULATOR_EXE=%LOCALAPPDATA%\Android\Sdk\emulator\emulator.exe"
set "ADB_EXE=%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe"

set "FLUTTER_BAT=flutter"
if exist "C:\src\flutter\bin\flutter.bat" (
    set "FLUTTER_BAT=C:\src\flutter\bin\flutter.bat"
) else if exist "D:\flutter\bin\flutter.bat" (
    set "FLUTTER_BAT=D:\flutter\bin\flutter.bat"
)

if not exist "%ADB_EXE%" (
    set "ADB_EXE=adb"
)

echo [1/3] Checking if Android Emulator is running...
"%ADB_EXE%" devices | findstr "emulator-" >nul
if errorlevel 1 (
    echo Starting Android Emulator...
    if exist "%EMULATOR_EXE%" (
        start "" "%EMULATOR_EXE%" -avd Medium_Phone_API_37.0
    ) else (
        start "" emulator -avd Medium_Phone_API_37.0
    )
    echo Waiting for emulator process to start...
    timeout /t 5 /nobreak >nul
) else (
    echo Emulator is already running!
)

echo.
echo [2/3] Waiting for emulator to boot up completely...
"%ADB_EXE%" wait-for-device

set /a RETRIES=0
:wait_boot_loop
for /f "tokens=*" %%i in ('"%ADB_EXE%" shell getprop sys.boot_completed 2^>nul') do set BOOT_DONE=%%i
if not "!BOOT_DONE!"=="1" (
    set /a RETRIES+=1
    if !RETRIES! geq 60 (
        echo [WARNING] Boot check timed out, attempting to proceed...
        goto boot_finished
    )
    timeout /t 2 /nobreak >nul
    goto wait_boot_loop
)

:boot_finished
echo Device is ready and booted!

echo.
echo [3/3] Launching Flutter app on Android emulator...
cd /d "%~dp0mobile"
"%FLUTTER_BAT%" run -d android

pause
