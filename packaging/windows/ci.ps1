# Disposable GitHub-hosted Windows runner only. Never run installation tests on a user's profile.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Installation checks require a fresh GitHub-hosted runner.'
}
function Invoke-Installer($file, $options) {
    $result = Start-Process -FilePath $file -Wait -PassThru -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART $options"
    if ($result.ExitCode -ne 0) { throw "$file failed ($($result.ExitCode))" }
}

# Pinned to the published JRSoftware.InnoSetup 6.7.1 WinGet manifest.
$inno = "$env:RUNNER_TEMP\innosetup.exe"
Invoke-WebRequest -Uri 'https://github.com/jrsoftware/issrc/releases/download/is-6_7_1/innosetup-6.7.1.exe' -OutFile $inno
if ((Get-FileHash $inno).Hash -ne '4d11e8050b6185e0d49bd9e8cc661a7a59f44959a621d31d11033124c4e8a7b0') {
    throw 'Inno Setup checksum mismatch.'
}
Invoke-Installer $inno "/CURRENTUSER /DIR=`"$env:RUNNER_TEMP\inno6`""
$env:ISCC = "$env:RUNNER_TEMP\inno6\ISCC.exe"
& .\build_windows.cmd
if ($LASTEXITCODE -ne 0) { throw 'Windows build failed.' }

$setup = (Resolve-Path 'dist\MuxWing-Windows-x64-Setup.exe').Path
$installed = "$env:LOCALAPPDATA\Programs\MuxWing"
$portable = "$env:RUNNER_TEMP\portable"
Expand-Archive -LiteralPath 'dist\MuxWing-Windows-x64.zip' -DestinationPath $portable
$sentinels = foreach ($dir in 'MuxWing','ChatGPT Switcher') {
    $data = Join-Path $env:LOCALAPPDATA $dir
    New-Item -ItemType Directory -Path $data | Out-Null
    foreach ($name in 'profiles.json','keys.dat','history.sqlite','desktop-settings.json') {
        $path = Join-Path $data $name
        Set-Content -LiteralPath $path -Value 'preserve' -NoNewline
        $path
    }
}
function Assert-DataPreserved {
    foreach ($path in $sentinels) {
        if ((Get-Content -LiteralPath $path -Raw) -ne 'preserve') { throw "Changed $path" }
    }
}

$startMenu = Join-Path ([Environment]::GetFolderPath('Programs')) 'MuxWing.lnk'
$desktop = Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'MuxWing.lnk'
# Install over a portable user's profile, then replace an older app payload.
foreach ($pass in 1,2) {
    if ($pass -eq 1) {
        Invoke-Installer $setup ''
    } else {
        Set-Content -LiteralPath "$installed\data\app.so" -Value 'old build'
        Invoke-Installer $setup '/TASKS="desktopicon"'
    }
    Assert-DataPreserved
    foreach ($item in Get-ChildItem $portable -Recurse -File) {
        $target = Join-Path $installed ([IO.Path]::GetRelativePath($portable, $item.FullName))
        if ((Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $item.FullName).Hash) {
            throw "Installation mismatch: $target"
        }
    }
    if (!(Test-Path -LiteralPath $startMenu)) { throw 'Missing Start menu shortcut.' }
    if ((Test-Path -LiteralPath $desktop) -ne ($pass -eq 2)) { throw 'Desktop shortcut preference ignored.' }
}
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
if (!(Test-Path $runKey)) { New-Item -Path $runKey | Out-Null }
New-ItemProperty -Path $runKey -Name MuxWing -Value ('"' + $installed + '\MuxWing.exe"') -PropertyType String | Out-Null
Invoke-Installer "$installed\unins000.exe" ''
if ((Get-Item -Path $runKey).GetValue('MuxWing')) { throw 'Uninstall left a login item.' }
Assert-DataPreserved
foreach ($path in "$installed\MuxWing.exe",$startMenu,$desktop) {
    if (Test-Path -LiteralPath $path) { throw "Uninstall left $path" }
}
