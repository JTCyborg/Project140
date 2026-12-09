@echo off
setlocal
set "ROOT=%~dp0..\.."
for %%I in ("%ROOT%") do set "ROOT=%%~fI"
set "SJASMPLUS=%ROOT%\tools\sjasmplus.exe"
set "ASM=%ROOT%\tools\z80\SPECTRANET_ZXSTAR.asm"
set "OUTDIR=%ROOT%\build\spectranet-zxstar"
set "RESULT=0"
set "QUIET="
if /i "%~1"=="/quiet" set "QUIET=1"

if not exist "%SJASMPLUS%" (
    echo [ERROR] SjASMPlus not found: "%SJASMPLUS%"
    set "RESULT=1"
    goto :finish
)
if not exist "%ASM%" (
    echo [ERROR] ZX Star launcher source not found: "%ASM%"
    set "RESULT=1"
    goto :finish
)
if not exist "%OUTDIR%" mkdir "%OUTDIR%"
if errorlevel 1 (
    echo [ERROR] Cannot create output directory: "%OUTDIR%"
    set "RESULT=1"
    goto :finish
)
echo [SPECTRANET] Building zx.star.is launcher disk...
pushd "%OUTDIR%"
if errorlevel 1 (
    echo [ERROR] Cannot enter output directory: "%OUTDIR%"
    set "RESULT=1"
    goto :finish
)
"%SJASMPLUS%" --dirbol --lst=SPECTRANET_ZXSTAR.lst --sym=SPECTRANET_ZXSTAR.map "../../tools/z80/SPECTRANET_ZXSTAR.asm"
set "RESULT=%ERRORLEVEL%"
popd
if not "%RESULT%"=="0" goto :finish
if not exist "%OUTDIR%\SpectranetZXStar.TRD" (
    echo [ERROR] TR-DOS image was not generated.
    set "RESULT=1"
    goto :finish
)
echo [OK] Created "%OUTDIR%\SpectranetZXStar.TRD"
:finish
if not defined QUIET (
    echo.
    if "%RESULT%"=="0" (echo [BUILD] Finished successfully.) else (echo [BUILD] Failed with exit code %RESULT%.)
    pause >nul
)
exit /b %RESULT%
