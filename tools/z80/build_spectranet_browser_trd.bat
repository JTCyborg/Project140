@echo off
setlocal
set "ROOT=%~dp0..\.."
for %%I in ("%ROOT%") do set "ROOT=%%~fI"
set "SJASMPLUS=%ROOT%\tools\sjasmplus.exe"
set "ASM=%ROOT%\tools\z80\SPECTRANET_BROWSER.asm"
set "OUTDIR=%ROOT%\build\spectranet-browser"
set "RESULT=0"
set "QUIET="

if /i "%~1"=="/quiet" set "QUIET=1"

if not exist "%SJASMPLUS%" (
    echo [ERROR] SjASMPlus not found: "%SJASMPLUS%"
    set "RESULT=1"
    goto :finish
)
if not exist "%ASM%" (
    echo [ERROR] Browser assembly source not found: "%ASM%"
    set "RESULT=1"
    goto :finish
)
if not exist "%OUTDIR%" mkdir "%OUTDIR%"
if errorlevel 1 (
    echo [ERROR] Cannot create output directory: "%OUTDIR%"
    set "RESULT=1"
    goto :finish
)

echo [SPECTRANET] Building TNFS browser TR-DOS image...
pushd "%OUTDIR%"
if errorlevel 1 (
    echo [ERROR] Cannot enter output directory: "%OUTDIR%"
    set "RESULT=1"
    goto :finish
)

"%SJASMPLUS%" --dirbol --lst=SPECTRANET_BROWSER.lst --sym=SPECTRANET_BROWSER.map "../../tools/z80/SPECTRANET_BROWSER.asm"
set "RESULT=%ERRORLEVEL%"
popd

if not "%RESULT%"=="0" (
    echo [ERROR] SjASMPlus failed with exit code %RESULT%.
    goto :finish
)
if not exist "%OUTDIR%\SpectranetBrowser.TRD" (
    echo [ERROR] TR-DOS image was not generated.
    set "RESULT=1"
    goto :finish
)

echo [OK] Created "%OUTDIR%\SpectranetBrowser.TRD"
echo [OK] BOOT.B and BROWSER.B contain the interactive TNFS browser.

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
