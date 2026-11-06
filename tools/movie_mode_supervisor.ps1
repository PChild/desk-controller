$ErrorActionPreference = "Stop"

$agentPath = Join-Path $PSScriptRoot "movie_mode_agent.ps1"
$pidFile = Join-Path `
    ([IO.Path]::GetTempPath()) `
    "desk_controller_movie_mode.pid"
$logFile = Join-Path `
    ([IO.Path]::GetTempPath()) `
    "desk_controller_movie_mode.log"

function Write-AgentLog {
    param([string]$Message)

    $line = (
        [DateTime]::Now.ToString("yyyy-MM-dd HH:mm:ss") +
        " " +
        $Message
    )

    Add-Content `
        -LiteralPath $logFile `
        -Value $line `
        -Encoding UTF8 `
        -ErrorAction SilentlyContinue
}

if (-not (Test-Path -LiteralPath $agentPath)) {
    throw "Missing movie-mode agent: $agentPath"
}

Set-Content `
    -LiteralPath $pidFile `
    -Value $PID `
    -Encoding ASCII

Write-AgentLog "Supervisor started with PID $PID."

while ($true) {
    try {
        & $agentPath
        Write-AgentLog "Agent stopped without an error; restarting."
    }
    catch {
        Write-AgentLog (
            "Agent failed: " +
            $_.Exception.Message
        )
    }

    # The agent removes its PID file during orderly shutdown. Restore the
    # supervisor PID before waiting so the installer can always replace it.
    Set-Content `
        -LiteralPath $pidFile `
        -Value $PID `
        -Encoding ASCII

    Start-Sleep -Seconds 2
}
