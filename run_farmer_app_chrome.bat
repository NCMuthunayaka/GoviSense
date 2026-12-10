@echo off
echo ========================================================
echo   Launching GoviSense Mobile App in Chrome...
echo ========================================================

set "FLUTTER_BAT=flutter"
if exist "C:\src\flutter\bin\flutter.bat" (
    set "FLUTTER_BAT=C:\src\flutter\bin\flutter.bat"
) else if exist "D:\flutter\bin\flutter.bat" (
    set "FLUTTER_BAT=D:\flutter\bin\flutter.bat"
)

cd /d "%~dp0mobile"
"%FLUTTER_BAT%" run -d chrome
pause
