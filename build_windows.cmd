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
set "release=build\windows\x64\runner\Release"
if not exist "%release%\MuxWing.exe" exit /b 1
if not exist "%release%\SwitcherCompact.exe" exit /b 1
if not exist "%release%\flutter_windows.dll" exit /b 1
if not exist "%release%\data\app.so" exit /b 1
if not exist "%release%\data\flutter_assets\assets\switcher.png" exit /b 1
if not exist dist mkdir dist
powershell.exe -NoProfile -NonInteractive -Command "$ErrorActionPreference='Stop'; $files = Get-ChildItem -LiteralPath $env:release | Where-Object { $_.Name -ne 'MDCSwitcher.exe' }; Compress-Archive -LiteralPath $files.FullName -DestinationPath 'dist\MuxWing-Windows-x64.zip' -Force"
if errorlevel 1 exit /b 1
echo Built dist\MuxWing-Windows-x64.zip
echo Extract the whole archive before starting MuxWing.exe.
