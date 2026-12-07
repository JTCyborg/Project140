@echo off
setlocal
set "ROOT=%~dp0..\.."
set "SJASMPLUS=%ROOT%\tools\sjasmplus.exe"
set "ASM=%ROOT%\tools\z80\SPECTRANET_TEST.asm"
set "OUTDIR=%ROOT%\build\spectranet-test"
set "RESULT=0"

if not exist "%SJASMPLUS%" (
    echo [ERROR] SjASMPlus not found: "%SJASMPLUS%"
    set "RESULT=1"
    goto :finish
)
if not exist "%ASM%" (
    echo [ERROR] Assembly source not found: "%ASM%"
    set "RESULT=1"
    goto :finish
)
if not exist "%OUTDIR%" mkdir "%OUTDIR%"
if errorlevel 1 (
    echo [ERROR] Cannot create output directory: "%OUTDIR%"
    set "RESULT=1"
    goto :finish
)

echo [SPECTRANET] Building bootable TR-DOS test image...
pushd "%OUTDIR%"
if errorlevel 1 (
    echo [ERROR] Cannot enter output directory: "%OUTDIR%"
    set "RESULT=1"
    goto :finish
)

"%SJASMPLUS%" --dirbol --lst=SPECTRANET_TEST.lst --sym=SPECTRANET_TEST.map "../../tools/z80/SPECTRANET_TEST.asm"
set "RESULT=%ERRORLEVEL%"
popd

if not "%RESULT%"=="0" (
    echo [ERROR] SjASMPlus failed with exit code %RESULT%.
    goto :finish
)
if not exist "%OUTDIR%\SpectranetTest.TRD" (
    echo [ERROR] TRD image was not generated.
    set "RESULT=1"
    goto :finish
)

echo [OK] Created "%OUTDIR%\SpectranetTest.TRD"
echo [OK] Listing: "%OUTDIR%\SPECTRANET_TEST.lst"
echo [OK] Symbols: "%OUTDIR%\SPECTRANET_TEST.map"

:finish
echo.
if "%RESULT%"=="0" (
    echo [BUILD] Finished successfully.
) else (
    echo [BUILD] Failed with exit code %RESULT%.
)
echo Press any key to close this window...
pause >nul
exit /b %RESULT%
