@echo off
setlocal
set "ROOT=%~dp0tnfs-root"
if not "%~1"=="" set "ROOT=%~1"

if not exist "%ROOT%\" (
    echo [TNFS] Export directory not found:
    echo        "%ROOT%"
    echo.
    echo Usage: %~nx0 [directory-to-export]
    pause
    exit /b 1
)

echo [TNFS] Starting the local Spectranet TNFS test server.
echo [TNFS] Export: "%ROOT%"
echo.
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0run_spectranet_tnfs_server.ps1" -Root "%ROOT%"
set "RESULT=%ERRORLEVEL%"
echo.
if not "%RESULT%"=="0" echo [TNFS] Server exited with code %RESULT%.
pause
exit /b %RESULT%
