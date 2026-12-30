# Keeps the movie-mode agent running. Started hidden at login.
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "movie_mode_common.ps1")

$agentPath = Join-Path $PSScriptRoot "movie_mode_agent.ps1"

# Two supervisors would compete for the UDP port.
$mutex = [Threading.Mutex]::new($false, "Local\DeskControllerMovieModeSupervisor")

try {
    $acquired = $mutex.WaitOne(0)
}
catch [Threading.AbandonedMutexException] {
    $acquired = $true
}

if (-not $acquired) {
    Write-MovieModeLog "Another supervisor is already running; PID $PID is exiting."
    exit 0
}

Write-MovieModePidFile
Write-MovieModeLog "Supervisor started with PID $PID."
$delay = 2

while ($true) {
    $started = [DateTime]::UtcNow

    try {
        & $agentPath
        Write-MovieModeLog "Agent stopped without an error; restarting."
    }
    catch {
        Write-MovieModeLog "Agent failed: $($_.Exception.Message)"
    }

    # Back off while the agent keeps failing, for example on a bad config.
    if (([DateTime]::UtcNow - $started).TotalSeconds -gt 60) {
        $delay = 2
    }

    Start-Sleep -Seconds $delay
    $delay = [Math]::Min($delay * 2, 60)
}
