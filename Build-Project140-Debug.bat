@echo off
setlocal EnableExtensions
title Project140 - x86 Debug Build

cd /d "%~dp0"
if errorlevel 1 goto :error

set "P140_ROOT=%CD%"
set "EMU=%P140_ROOT%\x32\emul.exe"
set "BUILD_INFO=%P140_ROOT%\x32\build-info.txt"
set "BACKUP_TAG=%RANDOM%_%RANDOM%"
set "EMU_BACKUP=%TEMP%\Project140-emul-%BACKUP_TAG%.exe"
set "INFO_BACKUP=%TEMP%\Project140-build-info-%BACKUP_TAG%.txt"
set "HAD_OLD_EMU="
set "HAD_OLD_INFO="

echo ========================================
echo   Project140 - x86 Debug Build
echo ========================================
echo.

if not exist "%P140_ROOT%\c32-rebuild-debug.cmd" (
    echo [ERROR] c32-rebuild-debug.cmd not found.
    goto :error
)
if not exist "%P140_ROOT%\Makefile" (
    echo [ERROR] Root Makefile not found.
    goto :error
)
if not exist "%P140_ROOT%\memory.cpp" (
    echo [ERROR] memory.cpp not found.
    goto :error
)
if not exist "%P140_ROOT%\io.cpp" (
    echo [ERROR] io.cpp not found.
    goto :error
)
if not exist "%P140_ROOT%\spectranet.cpp" (
    echo [ERROR] spectranet.cpp not found.
    goto :error
)
if not exist "%P140_ROOT%\spectranet.h" (
    echo [ERROR] spectranet.h not found.
    goto :error
)

echo [1/4] Preserving the previous executable and manifest...
if exist "%EMU%" (
    copy /y "%EMU%" "%EMU_BACKUP%" >nul
    if errorlevel 1 goto :error
    set "HAD_OLD_EMU=1"
)
if exist "%BUILD_INFO%" (
    copy /y "%BUILD_INFO%" "%INFO_BACKUP%" >nul
    if errorlevel 1 goto :error
    set "HAD_OLD_INFO=1"
)

if exist "%EMU%" del /f /q "%EMU%"
if exist "%EMU%" goto :error
if exist "%BUILD_INFO%" del /f /q "%BUILD_INFO%"

echo.
echo [2/4] Building the x86 emulator...
call "%P140_ROOT%\c32-rebuild-debug.cmd"
set "BUILD_RC=%ERRORLEVEL%"
if not "%BUILD_RC%"=="0" (
    echo [ERROR] Build failed with exit code %BUILD_RC%.
    goto :error
)

echo.
echo [3/4] Verifying the newly produced executable...
if not exist "%EMU%" goto :error
for %%F in ("%EMU%") do set "EMU_SIZE=%%~zF"
if "%EMU_SIZE%"=="0" goto :error

echo.
echo [4/4] Recording build and source fingerprints...
set "P140_ROOT=%P140_ROOT%"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
 "$ErrorActionPreference='Stop'; $r=$env:P140_ROOT; $e=Join-Path $r 'x32\emul.exe'; $m=Join-Path $r 'x32\build-info.txt'; $git=(& git -C $r rev-parse HEAD 2>$null); if($LASTEXITCODE -ne 0){$git='UNKNOWN'}; $s=(& git -C $r status --porcelain 2>$null); $dirty=if($LASTEXITCODE -eq 0){if($s){'YES'}else{'NO'}}else{'UNKNOWN'}; $files=@('Makefile','c32-rebuild-debug.cmd','memory.cpp','io.cpp','divmmc_rewrite.cpp','spectranet.cpp','spectranet.h','z80_main.inl','z80.cpp','init.cpp','mainloop.cpp','std.h','vars.cpp','emulkeys.cpp'); $sb=New-Object System.Text.StringBuilder; [void]$sb.AppendLine('COMMIT='+$git); [void]$sb.AppendLine('WORKTREE_DIRTY='+$dirty); [void]$sb.AppendLine('EXE=x32/emul.exe'); [void]$sb.AppendLine('EXE_SIZE='+(Get-Item -LiteralPath $e).Length); [void]$sb.AppendLine('EXE_SHA256='+(Get-FileHash -Algorithm SHA256 -LiteralPath $e).Hash); foreach($f in $files){$p=Join-Path $r $f; if(Test-Path -LiteralPath $p){$h=(Get-FileHash -Algorithm SHA256 -LiteralPath $p).Hash; [void]$sb.AppendLine(('SOURCE_'+$f.Replace('/','_').Replace('.','_').ToUpper()+'_SHA256='+$h))}}; [void]$sb.AppendLine('BUILT_UTC='+[DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')); [System.IO.File]::WriteAllText($m,$sb.ToString(),[System.Text.Encoding]::ASCII)"
if errorlevel 1 goto :error
if not exist "%BUILD_INFO%" goto :error

del /q "%EMU_BACKUP%" "%INFO_BACKUP%" 2>nul
echo.
type "%BUILD_INFO%"
echo.
echo [OK] Project140 x86 Debug build completed.
echo Run-Project140.bat verifies this executable before launching it.
echo.
pause
exit /b 0

:error
echo.
echo [ERROR] Project140 build pipeline failed.
if defined HAD_OLD_EMU (
    if exist "%EMU%" del /f /q "%EMU%"
    if exist "%EMU_BACKUP%" copy /y "%EMU_BACKUP%" "%EMU%" >nul
    if exist "%EMU%" echo [RECOVERY] Previous executable restored.
) else (
    if exist "%EMU%" del /f /q "%EMU%"
)
if defined HAD_OLD_INFO (
    if exist "%BUILD_INFO%" del /f /q "%BUILD_INFO%"
    if exist "%INFO_BACKUP%" copy /y "%INFO_BACKUP%" "%BUILD_INFO%" >nul
)
echo Do not run a partially built executable.
pause
exit /b 1
