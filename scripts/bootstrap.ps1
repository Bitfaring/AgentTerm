# Installs what is needed to build AgentTerm on Windows: the core, the Windows app and the Android
# app. What is there already is left as it is, so it can be run again.
#
#   powershell -ExecutionPolicy Bypass -File scripts\bootstrap.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
# What winget answers when there is nothing newer to install.
$wingetAlreadyInstalled = -1978335189
$needsNewTerminal = $false

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    throw "winget is not there. Install 'App Installer' from the Microsoft Store, then run this again."
}

function Test-Command([string]$Name) { [bool](Get-Command $Name -ErrorAction SilentlyContinue) }

function Install-Package([string]$Id, [string]$Label, [string[]]$More = @()) {
    Write-Host "[install] $Label ($Id)"
    & winget install --id $Id --exact --accept-source-agreements --accept-package-agreements @More
    if ($LASTEXITCODE -notin 0, $wingetAlreadyInstalled) { throw "winget could not install $Id (exit $LASTEXITCODE)" }
}

# For this run, and for every terminal opened from now on.
function Add-ToPath([string]$Folder) {
    $env:PATH = "$Folder;$env:PATH"
    $kept = @([Environment]::GetEnvironmentVariable('Path', 'User') -split ';' | Where-Object { $_ })
    if (@($kept | ForEach-Object { $_.TrimEnd('\') }) -contains $Folder.TrimEnd('\')) { return }
    [Environment]::SetEnvironmentVariable('Path', (($kept + $Folder) -join ';'), 'User')
    Write-Host "[install] $Folder is on your PATH"
}

function Invoke-Checked([string]$Program, [string[]]$Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program $Arguments failed (exit $LASTEXITCODE)" }
}

# The linker of Rust's Windows target.
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$visualStudio = if (Test-Path $vswhere) {
    & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
}
if ($visualStudio) {
    Write-Host "[ok]      Visual Studio C++ build tools ($visualStudio)"
} else {
    Install-Package 'Microsoft.VisualStudio.BuildTools' 'Visual Studio C++ build tools' @(
        '--override', '--passive --wait --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended')
    $needsNewTerminal = $true
}

if (-not (Test-Command rustup)) {
    Install-Package 'Rustlang.Rustup' 'Rust'
    $env:PATH = "$env:USERPROFILE\.cargo\bin;$env:PATH"
    $needsNewTerminal = $true
}
Write-Host "[ok]      $(rustc --version)"

# Its installer does not put it on the PATH.
$makeFolder = "${env:ProgramFiles(x86)}\GnuWin32\bin"
if (-not (Test-Command make)) {
    if (-not (Test-Path "$makeFolder\make.exe")) { Install-Package 'GnuWin32.Make' 'GNU make' }
    Add-ToPath $makeFolder
    $needsNewTerminal = $true
}
Write-Host "[ok]      make ($((Get-Command make).Source))"

Invoke-Checked rustup @('target', 'add', 'wasm32-unknown-unknown')
& (Join-Path $PSScriptRoot 'fetch-native.ps1')

# Android. The versions are those the app names.
$gradle = Get-Content (Join-Path $root 'client\android\app\build.gradle.kts') -Raw
$ndkVersion = [regex]::Match($gradle, 'ndkVersion = "(.+?)"').Groups[1].Value
if (-not $ndkVersion) { throw 'client\android\app\build.gradle.kts names no ndkVersion' }
$sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
if (Test-Command java) {
    Write-Host "[ok]      Java ($((Get-Command java).Source))"
} else {
    Install-Package 'Microsoft.OpenJDK.21' 'JDK 21'
    $needsNewTerminal = $true
}

$ndk = Join-Path $sdk "ndk\$ndkVersion"
if (-not (Test-Path $ndk)) {
    $manager = Get-ChildItem (Join-Path $sdk 'cmdline-tools\*\bin\sdkmanager.bat') -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($manager) {
        Write-Host "[install] Android NDK $ndkVersion"
        # Judged by its folder: newer tools answer with an error also when it went well.
        & $manager.FullName "ndk;$ndkVersion"
    }
}
if (Test-Path $ndk) {
    Write-Host "[ok]      Android NDK $ndkVersion ($sdk)"
    Invoke-Checked rustup @('target', 'add', 'aarch64-linux-android')
    if (Test-Path (Join-Path $root '.native\ghostty-vt-android\aarch64\libghostty-vt.a')) {
        Write-Host '[ok]      libghostty-vt for Android'
    } else {
        & (Join-Path $PSScriptRoot 'build-android-native.ps1')
    }
} else {
    Write-Host "[action]  Only for the Android app: there is no NDK $ndkVersion in $sdk."
    Write-Host '          Install Android Studio with its SDK Command-line Tools, then run this again.'
    Write-Host '          An SDK that is elsewhere is named by ANDROID_HOME.'
}

Write-Host ''
Write-Host "Ready. 'make' lists what can be made."
if ($needsNewTerminal) { Write-Host 'Open a new terminal first: the PATH has changed.' }
