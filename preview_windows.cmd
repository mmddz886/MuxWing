@echo off
setlocal
cd /d "%~dp0"
set "app=build\windows\x64\runner\Release\MDCSwitcher.exe"
if not exist "%app%" (
  echo Please run build_windows.cmd first.
  pause
  exit /b 1
)
start "" "%app%" --preview --trace-motion
