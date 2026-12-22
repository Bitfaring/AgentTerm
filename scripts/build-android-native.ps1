# Builds libghostty-vt for Android into .native, from its official source: there is no official
# build of it for Android. Needs the Android NDK. Downloads are pinned by SHA-256.
param([string[]]$Architectures = @("aarch64"))

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$root = Split-Path $PSScriptRoot -Parent
$native = Join-Path $root ".native"
$work = Join-Path $native "android-build"
$version = "1.1.0"
$zigVersion = "0.17.0"
$minimumApi = 26

$downloads = @(
    @{ Url = "https://release.files.ghostty.org/libghostty-vt/$version/libghostty-vt-$version.tar.gz"
       Sha256 = "e6bc7f1299b57c74c61fbf8d8a05cc102974d0a848731dae568bb7a362eee570"; Makes = "libghostty-vt-$version" },
    @{ Url = "https://release.files.ghostty.org/libghostty-vt/$version/libghostty-vt-$version-deps.tar.gz"
       Sha256 = "a4165a3ad16193a0740eb77d1b1379d43cfd90f42d42a89bf74ce21794eb5ac8"; Makes = "libghostty-vt-$version-deps" },
    @{ Url = "https://ziglang.org/download/$zigVersion/zig-x86_64-windows-$zigVersion.zip"
       Sha256 = "b5663f69581dcf391293fbf16c06cb80d81d806545ce618b4d0bab7f0eb8c428"; Makes = "zig-x86_64-windows-$zigVersion" }
)

$sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA "Android\Sdk" }
$ndk = Get-ChildItem (Join-Path $sdk "ndk") -Directory -ErrorAction SilentlyContinue |
    Sort-Object { [version]$_.Name } | Select-Object -Last 1
if (-not $ndk) { throw "The Android NDK is not installed in $sdk" }

New-Item -ItemType Directory -Force $work | Out-Null
foreach ($download in $downloads) {
    if (Test-Path (Join-Path $work $download.Makes)) { continue }
    $file = Join-Path $work ([IO.Path]::GetFileName($download.Url))
    Invoke-WebRequest $download.Url -OutFile $file -UseBasicParsing
    $actual = (Get-FileHash $file -Algorithm SHA256).Hash
    if ($actual -ne $download.Sha256) { Remove-Item $file; throw "$($download.Url) is not the pinned file" }
    & "$env:SystemRoot\System32\tar.exe" -xf $file -C $work
    if ($LASTEXITCODE -ne 0) { throw "$file could not be unpacked" }
    Remove-Item $file
}

$env:ANDROID_NDK_HOME = $ndk.FullName
$env:ZIG_GLOBAL_CACHE_DIR = Join-Path $work "zig-cache"
$zig = Join-Path $work "zig-x86_64-windows-$zigVersion\zig.exe"
foreach ($architecture in $Architectures) {
    $out = Join-Path $work "out-$architecture"
    Push-Location (Join-Path $work "libghostty-vt-$version")
    try {
        # The cache is named in full: Zig on Windows looks for its helpers in the wrong folder otherwise.
        # Installing the shared library needs the right to make links, so this step fails without it. Only the static one is used.
        $ErrorActionPreference = "Continue"
        & $zig build -Demit-lib-vt "-Dtarget=$architecture-linux-android.$minimumApi" -Doptimize=ReleaseFast -Dstrip=true `
            --system (Join-Path $work "libghostty-vt-$version-deps") --cache-dir (Join-Path $work "cache") --prefix $out *> "$out.log"
        $ErrorActionPreference = "Stop"
    } finally { Pop-Location }
    $library = Join-Path $out "lib\libghostty-vt.a"
    if (-not (Test-Path $library)) { throw "libghostty-vt was not built for ${architecture}: see $out.log" }
    $target = Join-Path $native "ghostty-vt-android\$architecture"
    New-Item -ItemType Directory -Force $target | Out-Null
    Copy-Item $library $target -Force
    Write-Host "libghostty-vt $version for Android $architecture is in $target"
}
