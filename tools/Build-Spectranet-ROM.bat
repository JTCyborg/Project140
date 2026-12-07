@echo off
setlocal
set "ROOT=%~dp0.."
for %%I in ("%ROOT%") do set "ROOT=%%~fI"

echo [Spectranet] Updating pinned original sources...
git -C "%ROOT%" submodule update --init --recursive -- tools/spectranet-src
if errorlevel 1 (
    echo ERROR: failed to initialize tools\spectranet-src
    exit /b 1
)

where wsl.exe >nul 2>&1
if errorlevel 1 (
    echo ERROR: WSL is required for the original GNU Z80 binutils build.
    echo Install WSL Ubuntu, then run:
    echo   sudo apt update
    echo   sudo apt install -y build-essential make perl python3 binutils-z80
    exit /b 1
)

echo [Spectranet] Checking WSL toolchain...
wsl.exe bash -lc "command -v make >/dev/null && command -v perl >/dev/null && command -v python3 >/dev/null && command -v z80-unknown-coff-as >/dev/null && command -v z80-unknown-coff-ld >/dev/null"
if errorlevel 1 (
    echo ERROR: missing WSL build dependencies.
    echo In your WSL Ubuntu terminal run:
    echo   sudo apt update
    echo   sudo apt install -y build-essential make perl python3 binutils-z80
    exit /b 1
)

echo [Spectranet] Building original R1002.1 firmware...
wsl.exe bash -lc "cd \"$(wslpath -a '%ROOT%')\" && bash tools/build_spectranet_rom.sh"
if errorlevel 1 (
    echo ERROR: Spectranet ROM build failed.
    exit /b 1
)

echo.
echo [OK] x32\spectranet.rom created.
exit /b 0
