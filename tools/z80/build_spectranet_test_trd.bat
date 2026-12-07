@echo off
setlocal
set "ROOT=%~dp0..\.."
set "SJASMPLUS=%ROOT%\tools\sjasmplus.exe"
set "ASM=%ROOT%\tools\z80\SPECTRANET_TEST.asm"
set "OUTDIR=%ROOT%\build\spectranet-test"

if not exist "%SJASMPLUS%" (
    echo [ERROR] SjASMPlus not found: "%SJASMPLUS%"
    exit /b 1
)
if not exist "%ASM%" (
    echo [ERROR] Assembly source not found: "%ASM%"
    exit /b 1
)
if not exist "%OUTDIR%" mkdir "%OUTDIR%"
if errorlevel 1 (
    echo [ERROR] Cannot create output directory: "%OUTDIR%"
    exit /b 1
)

echo [SPECTRANET] Building bootable TR-DOS test image...
pushd "%OUTDIR%"
"%SJASMPLUS%" --dirbol --lst=SPECTRANET_TEST.lst --sym=SPECTRANET_TEST.map "%ASM%"
set "RESULT=%ERRORLEVEL%"
popd

if not "%RESULT%"=="0" (
    echo [ERROR] SjASMPlus failed with exit code %RESULT%.
    exit /b %RESULT%
)
if not exist "%OUTDIR%\SpectranetTest.TRD" (
    echo [ERROR] TRD image was not generated.
    exit /b 1
)

echo [OK] Created "%OUTDIR%\SpectranetTest.TRD"
echo [OK] Listing: "%OUTDIR%\SPECTRANET_TEST.lst"
echo [OK] Symbols: "%OUTDIR%\SPECTRANET_TEST.map"
exit /b 0
