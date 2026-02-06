@echo off
setlocal EnableExtensions

REM Horch&Guck V1 - Windows Wrapper
REM Calls hug.ps1 with all arguments

set "HUG_ROOT=%~dp0"
set "PS_SCRIPT=%HUG_ROOT%hug.ps1"

REM Prefer PowerShell 7 (pwsh), fallback to Windows PowerShell
where pwsh >nul 2>&1
if %errorlevel%==0 (
    pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %*
) else (
    powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %*
)

endlocal
exit /b %errorlevel%
