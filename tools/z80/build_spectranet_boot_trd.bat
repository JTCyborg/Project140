@echo off
setlocal
set "ROOT=%~dp0..\\.."
set "SJASMPLUS=%ROOT%\\tools\\sjasmplus.exe"
set "ASM=%ROOT%\\tools\\z80\\SPECTRANET_BOOT.asm"
set "OUTDIR=%ROOT%\\build\\spectranet-tnfs-boot"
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

pushd "%OUTDIR%"
if errorlevel 1 (
    echo [ERROR] Cannot enter output directory: "%OUTDIR%"
    set "RESULT=1"
    goto :finish
)

echo [SPECTRANET] Building unattended TNFS boot TR-DOS image...
"%SJASMPLUS%" --dirbol --lst=SPECTRANET_BOOT.lst --sym=SPECTRANET_BOOT.map "../../tools/z80/SPECTRANET_BOOT.asm"
set "RESULT=%ERRORLEVEL%"
popd

if not "%RESULT%"=="0" (
    echo [ERROR] SjASMPlus failed with exit code %RESULT%.
    goto :finish
)
if not exist "%OUTDIR%\\SpectranetTNFSBoot.TRD" (
    echo [ERROR] TR-DOS image was not generated.
    set "RESULT=1"
    goto :finish
)

echo [OK] Created "%OUTDIR%\\SpectranetTNFSBoot.TRD"
echo [OK] The image auto-runs %mount, %fs 0 and %load "".
:finish
echo.
if "%RESULT%"=="0" (
    echo [BUILD] Finished successfully.
) else (
    echo [BUILD] Failed with exit code %RESULT%.
)
pause >nul
exit /b %RESULT%
