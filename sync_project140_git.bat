@echo off
setlocal EnableExtensions
title Project140 - Git synchronization

rem PROJECT140_REPO may override the repository path; otherwise use this BAT's folder.
if defined PROJECT140_REPO (set "PROJECT_DIR=%PROJECT140_REPO%") else (set "PROJECT_DIR=%~dp0")
for %%I in ("%PROJECT_DIR%\.") do set "PROJECT_DIR=%%~fI"
set "BRANCH=feature/spectranet"
set "STASH_SHA="
set "DIRTY="

echo.
echo ==========================================
echo   Project140 - Git synchronization
echo ==========================================
echo Repository: "%PROJECT_DIR%"
echo Branch:     %BRANCH%
echo.

if not exist "%PROJECT_DIR%\.git" goto :no_repo
where git.exe >nul 2>nul
if errorlevel 1 goto :no_git

for /f "delims=" %%B in ('git -C "%PROJECT_DIR%" branch --show-current 2^>nul') do set "CURRENT_BRANCH=%%B"
if not "%CURRENT_BRANCH%"=="%BRANCH%" goto :wrong_branch
if exist "%PROJECT_DIR%\.git\MERGE_HEAD" goto :unfinished
if exist "%PROJECT_DIR%\.git\rebase-merge" goto :unfinished
if exist "%PROJECT_DIR%\.git\rebase-apply" goto :unfinished

echo [1/4] Fetching origin...
git -C "%PROJECT_DIR%" fetch origin
if errorlevel 1 goto :error
for /f "delims=" %%L in ('git -C "%PROJECT_DIR%" rev-parse HEAD') do set "LOCAL_SHA=%%L"
for /f "delims=" %%R in ('git -C "%PROJECT_DIR%" rev-parse "origin/%BRANCH%"') do set "REMOTE_SHA=%%R"
if "%LOCAL_SHA%"=="%REMOTE_SHA%" goto :already_current

git -C "%PROJECT_DIR%" merge-base --is-ancestor HEAD "origin/%BRANCH%"
if errorlevel 1 goto :diverged

echo.
echo [2/4] Checking local changes...
git -C "%PROJECT_DIR%" status --short
for /f "delims=" %%S in ('git -C "%PROJECT_DIR%" status --porcelain') do set "DIRTY=1"
if defined DIRTY goto :save_changes
goto :fast_forward

:save_changes
echo.
echo [INFO] Saving tracked, staged, unstaged and untracked changes.
echo [INFO] Ignored build outputs are not included.
git -C "%PROJECT_DIR%" stash push --include-untracked -m "Project140 auto-sync safety backup"
if errorlevel 1 goto :error
set "DIRTY="
for /f "delims=" %%S in ('git -C "%PROJECT_DIR%" status --porcelain') do set "DIRTY=1"
if defined DIRTY goto :stash_failed
for /f "delims=" %%P in ('git -C "%PROJECT_DIR%" rev-parse -q --verify refs/stash 2^>nul') do set "STASH_SHA=%%P"
if not defined STASH_SHA goto :stash_missing
echo [INFO] Safety stash recorded: %STASH_SHA%
goto :fast_forward

:fast_forward
echo.
echo [3/4] Fast-forwarding local branch...
git -C "%PROJECT_DIR%" merge --ff-only "origin/%BRANCH%"
if errorlevel 1 goto :restore_after_failed_merge
if not defined STASH_SHA goto :no_restore
echo.
echo [4/4] Restoring local changes from safety stash...
git -C "%PROJECT_DIR%" stash apply --index "%STASH_SHA%"
if errorlevel 1 goto :stash_kept
echo [INFO] Safety backup retained in Git stash: %STASH_SHA%
goto :finish

:no_restore
echo [4/4] No local changes needed restoration.
goto :finish

:restore_after_failed_merge
if not defined STASH_SHA goto :error
echo [WARNING] Fast-forward failed. Restoring saved local changes.
git -C "%PROJECT_DIR%" stash apply --index "%STASH_SHA%"
if errorlevel 1 goto :stash_kept
goto :error

:finish
echo.
git -C "%PROJECT_DIR%" status --short --branch
echo.
echo [OK] Project140 synchronization completed.
pause
exit /b 0

:already_current
echo [OK] Local branch already matches origin/%BRANCH%.
echo Local modifications were not changed.
git -C "%PROJECT_DIR%" status --short --branch
pause
exit /b 0

:stash_failed
echo [ERROR] Working tree is still dirty after git stash push. No fast-forward attempted.
goto :error
:stash_missing
echo [ERROR] Working tree is clean but refs/stash is unavailable. Do not reset or clean files.
goto :error
:stash_kept
echo [IMPORTANT] Local changes could not be fully restored automatically.
echo Safety backup remains in Git stash: %STASH_SHA%
echo Do not run git stash drop or git clean.
goto :error
:no_repo
echo [ERROR] Git repository not found: "%PROJECT_DIR%"
goto :error
:no_git
echo [ERROR] git.exe was not found in PATH.
goto :error
:wrong_branch
echo [ERROR] Current branch is "%CURRENT_BRANCH%", expected "%BRANCH%".
goto :error
:unfinished
echo [ERROR] An unfinished merge or rebase exists. Resolve it first.
goto :error
:diverged
echo [ERROR] Local and remote histories diverged, or local commits are ahead.
echo No files were changed. Manual history review is required.
goto :error
:error
echo.
echo [ERROR] Synchronization stopped. Review the messages above.
pause
exit /b 1
