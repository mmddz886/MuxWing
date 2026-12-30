@echo off
setlocal
cd /d "%~dp0"
where flutter >nul 2>&1
if errorlevel 1 (
  echo Flutter is missing from PATH. See README.md.
  exit /b 1
)
call flutter pub get || exit /b 1
call dart analyze || exit /b 1
call flutter test --no-pub --reporter expanded || exit /b 1
call flutter build windows --release --no-pub || exit /b 1
set "packager=powershell.exe"
where pwsh.exe >nul 2>&1
if not errorlevel 1 set "packager=pwsh.exe"
"%packager%" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "packaging\windows\package.ps1"
if errorlevel 1 exit /b 1
echo Built dist\MuxWing-Windows-x64-Setup.exe and dist\MuxWing-Windows-x64.zip
