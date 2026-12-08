# Builds hearth-keys.dex from HearthKeys.java and prints it as base64 for
# Hearth/Services/FireTV/FireTVKeysDex.swift. Needs a JDK and the Android SDK
# (platforms/android-*/android.jar and build-tools/*/d8).
param(
    [string]$Sdk = "$env:LOCALAPPDATA\PersonalTVHome-tools\android-sdk",
    [string]$Jdk = "$env:LOCALAPPDATA\PersonalTVHome-tools\jdk"
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$out = Join-Path $here 'out'
Remove-Item -Recurse -Force $out -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force "$out\classes" | Out-Null
$androidJar = (Get-ChildItem "$Sdk\platforms\*\android.jar" | Sort-Object FullName | Select-Object -Last 1).FullName
$d8 = (Get-ChildItem "$Sdk\build-tools\*\d8.bat" | Sort-Object FullName | Select-Object -Last 1).FullName
$javac = (Get-ChildItem "$Jdk" -Recurse -Filter javac.exe | Select-Object -First 1).FullName
$env:JAVA_HOME = Split-Path (Split-Path $javac)
& $javac --release 8 -cp $androidJar -d "$out\classes" "$here\HearthKeys.java" 2>&1 | Where-Object { $_ -notmatch 'warning: \[options\]' }
& $d8 --min-api 26 --lib $androidJar --output $out "$out\classes\HearthKeys.class"
$dex = Join-Path $out 'classes.dex'
"dex bytes: $((Get-Item $dex).Length)"
[Convert]::ToBase64String([IO.File]::ReadAllBytes($dex)) | Set-Content (Join-Path $out 'classes.dex.b64') -NoNewline
