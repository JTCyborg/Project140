@echo off
setlocal EnableExtensions
title Project140 - Upload emulator console log

set "ROOT=%~dp0"
for %%I in ("%ROOT%.") do set "ROOT=%%~fI"
set "BRANCH=feature/spectranet"
set "LOG=%ROOT%\project140_console.txt"
set "SPLIT_DIR=%TEMP%\p140_log_split_%RANDOM%_%RANDOM%"
set "P140_LOG=%LOG%"
set "P140_SPLIT_DIR=%SPLIT_DIR%"

where git.exe >nul 2>nul
if errorlevel 1 (
    echo [ERROR] Git was not found in PATH.
    goto :error
)
where powershell.exe >nul 2>nul
if errorlevel 1 (
    echo [ERROR] Windows PowerShell was not found in PATH.
    goto :error
)
if not exist "%ROOT%\.git" (
    echo [ERROR] Git repository not found: "%ROOT%"
    goto :error
)
if not exist "%LOG%" (
    echo [ERROR] Log file not found: "%LOG%"
    echo Run the emulator with Run-Project140.bat first.
    goto :error
)
for /f "delims=" %%B in ('git -C "%ROOT%" branch --show-current 2^>nul') do set "CURRENT_BRANCH=%%B"
if not "%CURRENT_BRANCH%"=="%BRANCH%" (
    echo [ERROR] Current branch is "%CURRENT_BRANCH%", expected "%BRANCH%".
    goto :error
)

echo Checking the remote branch before creating a log commit...
git -C "%ROOT%" fetch origin
if errorlevel 1 goto :error
git -C "%ROOT%" merge-base --is-ancestor HEAD "origin/%BRANCH%"
if not errorlevel 1 (
    for /f "delims=" %%L in ('git -C "%ROOT%" rev-parse HEAD') do set "LOCAL_SHA=%%L"
    for /f "delims=" %%R in ('git -C "%ROOT%" rev-parse "origin/%BRANCH%"') do set "REMOTE_SHA=%%R"
    if not "%LOCAL_SHA%"=="%REMOTE_SHA%" (
        echo [ERROR] Local branch is behind origin. Run sync_project140_git.bat first.
        goto :error
    )
) else (
    git -C "%ROOT%" merge-base --is-ancestor "origin/%BRANCH%" HEAD
    if errorlevel 1 (
        echo [ERROR] Local and remote histories have diverged. Log upload stopped.
        goto :error
    )
)

rem Never include pre-staged user changes in the diagnostic-log commit.
git -C "%ROOT%" diff --cached --quiet
if errorlevel 1 (
    echo [ERROR] The Git index already contains staged changes.
    echo Commit or unstage them before uploading the log.
    goto :error
)

echo.
echo Splitting project140_console.txt into UTF-8 parts (700 KiB maximum)...
if exist "%SPLIT_DIR%" rmdir /s /q "%SPLIT_DIR%"
mkdir "%SPLIT_DIR%"
if errorlevel 1 goto :error
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
 "$ErrorActionPreference='Stop'; $src=$env:P140_LOG; $dir=$env:P140_SPLIT_DIR; $enc=New-Object System.Text.UTF8Encoding($false); $part=1; $size=0; $lines=New-Object 'System.Collections.Generic.List[string]'; foreach($line in [System.IO.File]::ReadLines($src)){ $n=$enc.GetByteCount($line)+2; if($size -gt 0 -and ($size+$n) -gt (700*1024)){ $name=('project140_console.part{0:D3}.txt' -f $part); [System.IO.File]::WriteAllLines([System.IO.Path]::Combine($dir,$name),$lines,$enc); Write-Host ('Created {0}: {1:N0} bytes' -f $name,$size); $part++; $lines.Clear(); $size=0 }; $lines.Add($line); $size+=$n }; if($lines.Count -gt 0){ $name=('project140_console.part{0:D3}.txt' -f $part); [System.IO.File]::WriteAllLines([System.IO.Path]::Combine($dir,$name),$lines,$enc); Write-Host ('Created {0}: {1:N0} bytes' -f $name,$size) }; if($part -eq 1 -and $lines.Count -eq 0){ throw 'The log is empty.' }"
if errorlevel 1 goto :error

rem Replace old generated parts only after the new split completed successfully.
del /q "%ROOT%\project140_console.part*.txt" 2>nul
copy /y "%SPLIT_DIR%\project140_console.part*.txt" "%ROOT%\" >nul
if errorlevel 1 goto :error
rmdir /s /q "%SPLIT_DIR%" 2>nul

echo.
echo Staging only the Project140 console log and its split parts...
git -C "%ROOT%" add -- "project140_console.txt" "project140_console.part*.txt"
if errorlevel 1 goto :error
git -C "%ROOT%" diff --cached --quiet
if not errorlevel 1 (
    echo [INFO] No changes in the Project140 log or its parts. Nothing to commit.
    pause
    exit /b 0
)
echo.
set /p "MESSAGE=Commit message [Update Project140 console log]: "
if not defined MESSAGE set "MESSAGE=Update Project140 console log"
git -C "%ROOT%" commit -m "%MESSAGE%"
if errorlevel 1 goto :error

echo.
echo Pushing the diagnostic commit to origin/%BRANCH%...
echo This script does not pull, rebase, stash, reset, or clean the worktree.
git -C "%ROOT%" push origin "HEAD:%BRANCH%"
if errorlevel 1 (
    echo.
    echo [ERROR] Push failed. The local log commit is preserved.
    echo Synchronize safely, then retry the push.
    goto :error
)
echo.
echo [OK] Project140 log and parts committed and pushed.
pause
exit /b 0

:error
if exist "%SPLIT_DIR%" rmdir /s /q "%SPLIT_DIR%" 2>nul
echo.
echo [ERROR] Upload stopped. Unrelated working-tree changes were not staged.
pause
exit /b 1
