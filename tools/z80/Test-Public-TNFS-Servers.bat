@echo off
setlocal
cd /d "%~dp0..\.."
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Test-Public-TNFS-Servers.ps1" %*
set "RESULT=%ERRORLEVEL%"
echo.
if "%RESULT%"=="0" (
    echo [OK] All tested public TNFS servers responded.
) else (
    echo [WARN] One or more TNFS servers failed. See public_tnfs_probe.txt.
)
echo.
pause
exit /b %RESULT%
