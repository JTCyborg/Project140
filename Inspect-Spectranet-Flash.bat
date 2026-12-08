@echo off
setlocal
set "ROOT=%~dp0..\.."
set "SCRIPT=%ROOT%\tools\spectranet\inspect_flash.py"
set "IMAGE=%ROOT%\x32\spectranet.rom"

if not exist "%SCRIPT%" (
    echo [ERROR] Inspector script not found: "%SCRIPT%"
    set "RESULT=2"
    goto :finish
)
if not exist "%IMAGE%" (
    echo [ERROR] Flash image not found: "%IMAGE%"
    set "RESULT=2"
    goto :finish
)

echo [SPECTRANET] Inspecting Flash image...
py -3 "%SCRIPT%" "%IMAGE%"
set "RESULT=%ERRORLEVEL%"

:finish
echo.
if "%RESULT%"=="0" (
    echo [OK] At least one executable module was found.
) else if "%RESULT%"=="1" (
    echo [WARNING] No executable ROM modules were found.
) else (
    echo [ERROR] Inspection failed with exit code %RESULT%.
)
echo Press any key to close this window...
pause >nul
exit /b %RESULT%
