<#
.SYNOPSIS
Builds AgentTerm for Windows and runs its tests.

.DESCRIPTION
    build.ps1                    the development build (AgentTerm Dev) into clients\windows\build\dev, and the tests
    build.ps1 -Channel release   the released app's name, port, link and data folder, into clients\windows\build\release;
                                 of the tests only those of the parts
    build.ps1 -SkipTests         without the tests
    build.ps1 -Into check        into clients\windows\build\check: beside a build whose programs are in use
    build.ps1 -Sanitize          into clients\windows\build\sanitized: the tests, stopping at memory used wrongly
    build.ps1 -Version x -Reports   what package.ps1 asks for: another version than VERSION's, and the reports

Needs Visual Studio 2022 or its Build Tools with the C++ workload, CMake and Ninja
(winget install Kitware.CMake Ninja-build.Ninja).
#>
param(
    [ValidateSet("dev", "release")] [string]$Channel = "dev",
    [switch]$SkipTests,
    [switch]$Sanitize,
    [string]$Version,
    [switch]$Reports,
    [string]$Into = $(if ($Sanitize) { "sanitized" } else { $Channel })
)
$ErrorActionPreference = "Stop"
$windows = Split-Path -Parent $PSScriptRoot
$build = Join-Path $windows "build\$Into"

function Add-DeveloperTools {
    if (Get-Command cl.exe -ErrorAction SilentlyContinue) { return }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path $vswhere)) { throw "Visual Studio 2022 or its Build Tools with the C++ workload is needed." }
    $studio = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $studio) { throw "Visual Studio is installed without the C++ workload." }
    # vcvars64 calls vswhere by its bare name.
    $env:Path = (Split-Path -Parent $vswhere) + ";" + $env:Path
    & cmd.exe /d /c "`"$studio\VC\Auxiliary\Build\vcvars64.bat`" >nul && set" | ForEach-Object {
        $name, $value = $_ -split "=", 2
        if ($name) { Set-Item -Path "env:$name" -Value $value }
    }
}

function Add-FromRegistryPath {
    # A tool winget has just installed is not on the PATH of a shell that was already open.
    foreach ($tool in "cmake.exe", "ninja.exe") {
        if (Get-Command $tool -ErrorAction SilentlyContinue) { continue }
        $env:Path += ";" + [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User")
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool is needed: winget install Kitware.CMake Ninja-build.Ninja" }
    }
}

& (Join-Path $PSScriptRoot "fetch-native.ps1")
Add-DeveloperTools
Add-FromRegistryPath
if (-not $Version) { $Version = (Get-Content (Join-Path (Split-Path -Parent (Split-Path -Parent $windows)) "VERSION") -Raw).Trim() }
cmake -S $windows -B $build -G Ninja "-DCMAKE_BUILD_TYPE=RelWithDebInfo" "-DAGENTTERM_CHANNEL=$Channel" "-DAGENTTERM_VERSION=$Version" "-DAGENTTERM_REPORTS=$(if ($Reports) { "ON" } else { "OFF" })" "-DAGENTTERM_SANITIZE=$(if ($Sanitize) { "ON" } else { "OFF" })"
if ($LASTEXITCODE) { exit $LASTEXITCODE }
cmake --build $build
if ($LASTEXITCODE) {
    $status = $LASTEXITCODE
    # Windows does not let go of a program that runs, which the linker says as "cannot open file".
    $running = Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith("$build\bin\", [StringComparison]::OrdinalIgnoreCase) }
    if ($running) { [Console]::Error.WriteLine("AgentTerm is running from $build\bin and may be in the way. Close its window and run 'make stop', which ends its sessions, then build again.") }
    exit $status
}
if (-not $SkipTests) {
    # What was freed is kept back to catch its use, 256 MB of it unless told: more than the test
    # of what the host holds for a slow client lets it grow.
    if ($Sanitize) { $env:ASAN_OPTIONS = "quarantine_size_mb=8:thread_local_quarantine_size_kb=64" }
    # Those that play a device need a stand-in for the push relay, which the released build does not take.
    $only = if ($Channel -eq "release") { "^unit$" } else { "." }
    ctest --test-dir $build --output-on-failure --parallel 4 --tests-regex $only
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
}
Write-Host "Built $build\bin"
