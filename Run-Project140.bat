@echo off
setlocal EnableExtensions
title Project140 - Emulator

set "ROOT=%~dp0"
for %%I in ("%ROOT%.") do set "ROOT=%%~fI"
set "EMU_DIR=%ROOT%\x32"
set "EMU=%EMU_DIR%\emul.exe"
set "BUILD_INFO=%EMU_DIR%\build-info.txt"
set "LOG=%ROOT%\project140_console.txt"
set "P140_ROOT=%ROOT%"
set "P140_EMU=%EMU%"
set "P140_BUILD_INFO=%BUILD_INFO%"

if not exist "%EMU%" (
    echo [ERROR] Emulator not found: "%EMU%"
    echo Run Build-Project140-Debug.bat first.
    pause
    exit /b 1
)
if not exist "%BUILD_INFO%" (
    echo [ERROR] Build manifest not found: "%BUILD_INFO%"
    echo Run Build-Project140-Debug.bat first.
    pause
    exit /b 1
)

echo Verifying emulator and active build inputs against the manifest...
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
 "$ErrorActionPreference='Stop'; $d=@{}; foreach($line in Get-Content -LiteralPath $env:P140_BUILD_INFO){if($line -match '^([^=]+)=(.*)$'){$d[$matches[1]]=$matches[2]}}; if(-not $d.ContainsKey('EXE_SHA256')){throw 'Manifest has no EXE_SHA256'}; if((Get-FileHash -Algorithm SHA256 -LiteralPath $env:P140_EMU).Hash -ne $d['EXE_SHA256']){throw 'emul.exe differs from the last successful build'}; $r=$env:P140_ROOT; foreach($f in @('Makefile','c32-rebuild-debug.cmd','memory.cpp','io.cpp','divmmc_rewrite.cpp','spectranet.cpp','spectranet.h','z80_main.inl','z80.cpp','init.cpp','mainloop.cpp','std.h','vars.cpp','emulkeys.cpp')){$k='SOURCE_'+$f.Replace('/','_').Replace('.','_').ToUpper()+'_SHA256'; if($d.ContainsKey($k)){$p=Join-Path $r $f; if(-not (Test-Path -LiteralPath $p)){throw ('Build input missing: '+$f)}; if((Get-FileHash -Algorithm SHA256 -LiteralPath $p).Hash -ne $d[$k]){throw ($f+' differs from the last successful build')}}}; Write-Host '[OK] Executable and recorded build inputs match.'"
if errorlevel 1 (
    echo [ERROR] Build verification failed.
    echo Rebuild before running. The emulator will not be started.
    pause
    exit /b 1
)

echo.
echo Building the auto-start BASIC TNFS connection disk...
call "%ROOT%\tools\z80\build_spectranet_connect_trd.bat" /quiet
if errorlevel 1 (
    echo [ERROR] Could not build the Spectranet connection disk.
    pause
    exit /b 1
)
if not exist "%ROOT%\build\spectranet-connect\SpectranetConnect.TRD" (
    echo [ERROR] Spectranet connection disk was not generated.
    pause
    exit /b 1
)

echo.
echo Verifying the Spectranet Flash image and BASIC mount configuration...
py -3 "%ROOT%\tools\spectranet\inspect_flash.py" "%EMU_DIR%\spectranet.rom"
if errorlevel 1 (
    echo.
    echo [ERROR] Spectranet Flash image is incomplete or does not have the required BASIC-mount configuration.
    echo Run Build-Spectranet-ROM.bat, then download and extract the
    echo spectranet-rom-r1002.1 artifact into the x32 folder.
    echo The emulator will not be started with an invalid Flash image.
    pause
    exit /b 1
)

echo.
echo Starting Project140...
echo Console output: "%LOG%"
echo.
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command ^
  "& { Set-Location -LiteralPath '%EMU_DIR%'; & '.\emul.exe' 2>&1 | Tee-Object -FilePath '%LOG%' }"
set "RUN_RC=%ERRORLEVEL%"
echo.
echo Emulator closed with exit code %RUN_RC%.
echo Log saved to: "%LOG%"
pause
exit /b %RUN_RC%
