# Downloads the native libraries the Windows app is built with into clients\windows\.native\ (ignored by git).
# Each is pinned by version and SHA-256, so a changed download is never used.
#
#   powershell -ExecutionPolicy Bypass -File clients\windows\scripts\fetch-native.ps1
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$native = Join-Path (Split-Path -Parent $PSScriptRoot) ".native"
$libraries = @(
    @{
        Name = "ghostty-vt"; Version = "1.1.0"
        Url = "https://release.files.ghostty.org/libghostty-vt/1.1.0/ghostty-vt-1.1.0-x86_64-windows-gnu.zip"
        Sha256 = "60682358c929102311e06f73581359bbf2f14deeb6aa146ceb56d013755a2d7c"
    },
    @{
        Name = "conpty"; Version = "1.25.261109001"
        Url = "https://api.nuget.org/v3-flatcontainer/microsoft.windows.console.conpty/1.25.261109001/microsoft.windows.console.conpty.1.25.261109001.nupkg"
        Sha256 = "3d77f535df848e44225c2a8912ac844fecb23f3057732b639f3034b587496f09"
    }
)

New-Item -ItemType Directory -Force $native | Out-Null
foreach ($library in $libraries) {
    $target = Join-Path $native $library.Name
    $stamp = Join-Path $target ".sha256"
    if ((Test-Path $stamp) -and ((Get-Content $stamp -Raw).Trim() -eq $library.Sha256)) {
        Write-Host "$($library.Name) $($library.Version): already here"
        continue
    }
    Write-Host "$($library.Name) $($library.Version): downloading"
    $archive = Join-Path $native "$($library.Name).zip"
    Invoke-WebRequest -Uri $library.Url -OutFile $archive -UseBasicParsing
    $actual = (Get-FileHash -Algorithm SHA256 $archive).Hash.ToLowerInvariant()
    if ($actual -ne $library.Sha256) {
        Remove-Item $archive
        throw "$($library.Name): the download's SHA-256 is $actual, not the pinned one"
    }
    if (Test-Path $target) { Remove-Item -Recurse -Force $target }
    Expand-Archive -Path $archive -DestinationPath $target
    Remove-Item $archive
    # The archive's own top folder, when it has just one, only adds the version to every path.
    $inside = @(Get-ChildItem $target)
    if ($inside.Count -eq 1 -and $inside[0].PSIsContainer) {
        Get-ChildItem $inside[0].FullName | Move-Item -Destination $target
        Remove-Item $inside[0].FullName
    }
    Set-Content -Path $stamp -Value $library.Sha256 -Encoding Ascii
}
