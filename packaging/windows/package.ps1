$ErrorActionPreference = 'Stop'
Set-Location "$PSScriptRoot\..\.."
$compiler = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
if ($env:ISCC) { $compiler = $env:ISCC }
elseif (Test-Path "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe") {
    $compiler = "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
}
if (!(Test-Path -LiteralPath $compiler)) {
    $compiler = (Get-Command ISCC.exe -ErrorAction Stop).Source
}
$language = "$(Split-Path $compiler)\Languages\ChineseSimplified.isl"
if (!(Test-Path -LiteralPath $language)) {
    # The Simplified Chinese translation is missing in some Inno Setup 6 distributions.
    $language = Join-Path $PWD 'build\ChineseSimplified.isl'
    $revision = '52df95759a3c1adccd01dc3593ea8716202e0565'
    if (!(Test-Path -LiteralPath $language)) {
        Invoke-WebRequest -UseBasicParsing -OutFile $language -Uri "https://raw.githubusercontent.com/jrsoftware/issrc/$revision/Files/Languages/ChineseSimplified.isl"
    }
    if ((Get-FileHash $language).Hash -ne 'e0b0b350e2245f3c5e65586dfe43d574f6e7f06f2261149aba284954b3fc9a8d') {
        throw 'ChineseSimplified.isl checksum mismatch.'
    }
}
$versionLine = (Select-String -Path pubspec.yaml -Pattern '^version:').Line
if ($versionLine -notmatch '^version:\s+(\d+\.\d+\.\d+)(?:\+\d+)?\s*$') {
    throw 'Expected a three-part version in pubspec.yaml.'
}
$version = $Matches[1]
$release = 'build\windows\x64\runner\Release'
$payload = (New-Item -ItemType Directory -Path "build\package-$([guid]::NewGuid())").FullName
try {
    # Both distributions use the same runtime files. Leave stale EXEs and debug symbols out.
    Copy-Item "$release\MuxWing.exe","$release\MuxWingCompact.exe","$release\*.dll" $payload
    Copy-Item "$release\data" $payload -Recurse

    # App-local VC runtime for machines without the system-wide redistributable.
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (!$vs) { throw 'Visual Studio C++ build tools not found.' }
    $crt = Get-Item "$vs\VC\Redist\MSVC\14.*\x64\Microsoft.VC*.CRT" -ErrorAction Stop |
        Sort-Object { [version]$_.Parent.Parent.Name } -Descending | Select-Object -First 1
    if (!$crt) { throw 'Visual C++ x64 redistributable files not found.' }
    Copy-Item "$($crt.FullName)\*.dll" $payload -Force
    foreach ($file in 'flutter_windows.dll','vcruntime140.dll','vcruntime140_1.dll','msvcp140.dll',
                      'data\icudtl.dat','data\app.so','data\flutter_assets\assets\muxwing.png') {
        if (!(Test-Path -LiteralPath "$payload\$file" -PathType Leaf)) { throw "Missing $file" }
    }
    New-Item -ItemType Directory -Path dist -Force | Out-Null
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = Join-Path $PWD 'dist\MuxWing-Windows-x64.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($payload, "$payload.zip")
    Move-Item -LiteralPath "$payload.zip" -Destination $zip -Force
    & $compiler "/DAppVersion=$version" "/DPayload=$payload" "/DChineseMessages=$language" "$PSScriptRoot\MuxWing.iss"
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed ($LASTEXITCODE)" }
} finally {
    Remove-Item -LiteralPath $payload -Recurse -Force
}
