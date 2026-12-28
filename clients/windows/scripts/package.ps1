<#
.SYNOPSIS
Makes the installer of AgentTerm for Windows, into dist.

.DESCRIPTION
    package.ps1                       builds the released app and makes dist\AgentTerm-<version>-windows-setup.exe,
                                      its .sha256 and the symbols that name the places of a crash report
    package.ps1 -Version 0.17.0-beta.1   under that version, whose numbers have to be those of VERSION
    package.ps1 -Reports              one that asks whether it may report (docs/RELEASE.md); ours only
    package.ps1 -Trial -From check    of the programs in clients\windows\build\check, under a name of its own, to try it with

AGENTTERM_SIGN_COMMAND, when set, signs the programs and the installer: a command with $f for the file, as
signtool sign /fd sha256 /tr http://timestamp.digicert.com /td sha256 /sha1 <thumbprint> $f
Without it nothing is signed, and Windows says so to whoever opens the installer.

Needs Inno Setup 6 (winget install JRSoftware.InnoSetup), and what build.ps1 does.
#>
param(
    [string]$Version,
    [switch]$Reports,
    [switch]$Trial,
    [string]$From
)
$ErrorActionPreference = "Stop"
$windows = Split-Path -Parent $PSScriptRoot
$root = Split-Path -Parent (Split-Path -Parent $windows)
$kept = (Get-Content (Join-Path $root "VERSION") -Raw).Trim()
if (-not $Version) { $Version = $kept }
if ($Version -notmatch "^\d+\.\d+\.\d+(-[a-z]+\.\d+)?$" -or ($Version -split "-")[0] -ne $kept) { throw "Not a version of ${kept}: $Version" }

$compiler = @("${env:ProgramFiles(x86)}\Inno Setup 6", "$env:LOCALAPPDATA\Programs\Inno Setup 6", "$env:ProgramFiles\Inno Setup 6") |
    ForEach-Object { Join-Path $_ "ISCC.exe" } | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $compiler) { throw "Inno Setup 6 is needed: winget install JRSoftware.InnoSetup" }

if (-not $From) {
    $From = "release"
    & (Join-Path $PSScriptRoot "build.ps1") -Channel release -SkipTests -Version $Version -Reports:$Reports
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
}
$programs = Join-Path $windows "build\$From\bin"
$dist = Join-Path $root "dist"
New-Item -ItemType Directory -Force $dist | Out-Null

function Invoke-Signing([string]$File) {
    # The command is the owner's, with its own quotes: cmd reads it as they typed it. Through the
    # environment, since this PowerShell spoils quotes within an argument.
    $env:AGENTTERM_SIGN_NOW = $env:AGENTTERM_SIGN_COMMAND.Replace('$f', '"' + $File + '"')
    & cmd.exe /d /c '%AGENTTERM_SIGN_NOW%' | Out-Host
    $env:AGENTTERM_SIGN_NOW = $null
    if ($LASTEXITCODE) { throw "$File could not be signed" }
}

$options = @("/Qp", "/O$dist", "/DAppVersion=$Version", "/DPrograms=$programs")
if ($Trial) { $options += "/DTrial" }
if ($env:AGENTTERM_SIGN_COMMAND) {
    foreach ($name in "AgentTerm.exe", "agenttermd.exe", "agenttermd-cli.exe", "ghostty-vt.dll") { Invoke-Signing (Join-Path $programs $name) }
    # Inno Setup signs the uninstaller while it makes it; $q is a quote and $f the file, quoted by it.
    $options += "/DSigned", ("/Ssign=" + $env:AGENTTERM_SIGN_COMMAND.Replace('"', '$q'))
} else {
    Write-Warning "Not signed: AGENTTERM_SIGN_COMMAND is not set."
}
& $compiler @options (Join-Path $root "packaging\windows\AgentTerm.iss")
if ($LASTEXITCODE) { exit $LASTEXITCODE }

$setup = "AgentTerm-$Version-windows-setup.exe"
$hash = (Get-FileHash -Algorithm SHA256 (Join-Path $dist $setup)).Hash.ToLowerInvariant()
[IO.File]::WriteAllText((Join-Path $dist "AgentTerm-$Version-windows-setup.sha256"), "$hash  $setup`n")
# What crash-place.ps1 needs: the programs as they were released, with their symbols.
$symbols = "AgentTerm.exe", "AgentTerm.pdb", "agenttermd.exe", "agenttermd.pdb" | ForEach-Object { Join-Path $programs $_ }
Compress-Archive -Force -Path $symbols -DestinationPath (Join-Path $dist "AgentTerm-$Version-windows-symbols.zip")
Write-Host "Made $dist\$setup"
