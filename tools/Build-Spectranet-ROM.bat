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

set "BASH="
if defined MSYS2_ROOT if exist "%MSYS2_ROOT%\usr\bin\bash.exe" set "BASH=%MSYS2_ROOT%\usr\bin\bash.exe"
if not defined BASH if exist "C:\msys64\usr\bin\bash.exe" set "BASH=C:\msys64\usr\bin\bash.exe"
if not defined BASH (
    for /f "delims=" %%B in ('where bash.exe 2^>nul') do if not defined BASH set "BASH=%%B"
)

if defined BASH (
    echo [Spectranet] Checking local GNU Z80 COFF toolchain...
    "%BASH%" -lc "for t in make perl python3 z80-unknown-coff-as z80-unknown-coff-ld z80-unknown-coff-ar z80-unknown-coff-ranlib; do command -v $t >/dev/null 2>&1 || exit 1; done"
    if not errorlevel 1 (
        echo [Spectranet] Building original R1002.1 firmware locally...
        "%BASH%" "%ROOT%\tools\build_spectranet_rom.sh"
        exit /b %ERRORLEVEL%
    )
)

echo.
echo [INFO] A local GNU Z80 COFF toolchain was not found.
echo [INFO] No WSL or Ubuntu installation is needed.
echo [INFO] The ROM is built by the repository's GitHub Actions workflow.
echo [INFO] Open the workflow page, run it, and download artifact:
echo        spectranet-rom-r1002.1
start "" "https://github.com/JTCyborg/Project140/actions/workflows/build-spectranet-rom.yml"
exit /b 0
