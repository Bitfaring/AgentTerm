<#
.SYNOPSIS
The small tasks behind `make` on Windows (clients\windows\windows.mk); `make` alone lists them.
#>
param(
    [Parameter(Mandatory)] [ValidateSet("help", "version", "run", "stop", "clean", "needs-mac")] [string]$Task,
    [string]$Target
)
$ErrorActionPreference = "Stop"
$windows = Split-Path -Parent $PSScriptRoot
$build = Join-Path $windows "build"
# As the programs themselves take it (core\Channel.h).
$port = if ($env:AGENTTERM_PORT) { $env:AGENTTERM_PORT } else { 7718 }

function Get-Version { (Get-Content (Join-Path (Split-Path -Parent (Split-Path -Parent $windows)) "VERSION") -Raw).Trim() }

function Stop-WithReason([string]$Reason) {
    [Console]::Error.WriteLine($Reason)
    exit 1
}

switch ($Task) {
    "help" {
        "AgentTerm $(Get-Version)"
        foreach ($line in Get-Content (Join-Path $windows "windows.mk")) {
            if ($line -match "^([a-z-]+):.*## (.+)$") { "  make {0,-14} {1}" -f $Matches[1], $Matches[2] }
        }
    }
    "version" { Get-Version }
    "run" { Start-Process (Join-Path $build "dev\bin\AgentTerm.exe") }
    "stop" {
        # The host makes this event for as long as it runs (core\HostSignal.h).
        $signal = $null
        if ([System.Threading.EventWaitHandle]::TryOpenExisting("Local\AgentTermHostStop-$port", [ref]$signal)) {
            [void]$signal.Set()
            "AgentTerm Dev's host was asked to stop."
        } else {
            "AgentTerm Dev's host is not running."
        }
    }
    "clean" {
        if (-not (Test-Path $build)) { return }
        # Not Get-Process: a 32-bit make starts a 32-bit PowerShell, which cannot see where 64-bit programs are.
        $running = Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith("$build\", [StringComparison]::OrdinalIgnoreCase) }
        if ($running) { Stop-WithReason "AgentTerm is running from the build output. Close its window and run 'make stop' first, which ends its sessions." }
        try { Remove-Item -Recurse -Force $build } catch { Stop-WithReason "The build output could not be removed whole: $($_.Exception.Message) Try again in a moment." }
    }
    "needs-mac" { Stop-WithReason "'make $Target' needs a Mac. 'make' lists what can be made on Windows." }
}
