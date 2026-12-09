@echo off
setlocal
set "ROOT=%~dp0..\.."
for %%I in ("%ROOT%") do set "ROOT=%%~fI"
set "SJASMPLUS=%ROOT%\tools\sjasmplus.exe"
set "ASM=%ROOT%\tools\z80\SPECTRANET_CONNECT.asm"
set "OUTDIR=%ROOT%\build\spectranet-connect"
set "RESULT=0"
set "QUIET="

if /i "%~1"=="/quiet" set "QUIET=1"

if not exist "%SJASMPLUS%" (
    echo [ERROR] SjASMPlus not found: "%SJASMPLUS%"
    set "RESULT=1"
    goto :finish
)
if not exist "%ASM%" (
    echo [ERROR] BASIC connection source not found: "%ASM%"
    set "RESULT=1"
    goto :finish
)
if not exist "%OUTDIR%" mkdir "%OUTDIR%"
if errorlevel 1 (
    echo [ERROR] Cannot create output directory: "%OUTDIR%"
    set "RESULT=1"
    goto :finish
)

echo [SPECTRANET] Building TNFS connection BASIC disk...
pushd "%OUTDIR%"
if errorlevel 1 (
    echo [ERROR] Cannot enter output directory: "%OUTDIR%"
    set "RESULT=1"
    goto :finish
)

"%SJASMPLUS%" --dirbol --lst=SPECTRANET_CONNECT.lst --sym=SPECTRANET_CONNECT.map "../../tools/z80/SPECTRANET_CONNECT.asm"
set "RESULT=%ERRORLEVEL%"
popd

if not "%RESULT%"=="0" (
    echo [ERROR] SjASMPlus failed with exit code %RESULT%.
    goto :finish
)
if not exist "%OUTDIR%\SpectranetConnect.TRD" (
    echo [ERROR] TR-DOS image was not generated.
    set "RESULT=1"
    goto :finish
)

echo [OK] Created "%OUTDIR%\SpectranetConnect.TRD"
echo [OK] BOOT.B and CONNECT.B both contain the TNFS mount program.

:finish
if not defined QUIET (
    echo.
    if "%RESULT%"=="0" (
        echo [BUILD] Finished successfully.
    ) else (
        echo [BUILD] Failed with exit code %RESULT%.
    )
    echo Press any key to close this window...
    pause >nul
)
exit /b %RESULT%
