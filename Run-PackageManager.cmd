@echo off
setlocal
rem Run-PackageManager.cmd - double-click this file to start PackageManager.ps1.
rem It first looks in its own folder, then searches your user folder.

set "SCRIPT=%~dp0PackageManager.ps1"
if exist "%SCRIPT%" goto run

set "SCRIPT="
for /f "delims=" %%F in ('powershell -NoProfile -Command "Get-ChildItem -Path $env:USERPROFILE -Recurse -Filter PackageManager.ps1 -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName"') do set "SCRIPT=%%F"

if not defined SCRIPT (
  echo PackageManager.ps1 was not found in your user folder.
  echo Put Run-PackageManager.cmd, PackageManager.ps1 and managers.txt in the same folder.
  pause
  exit /b 1
)

:run
echo Starting: "%SCRIPT%"
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
if errorlevel 1 pause
endlocal
