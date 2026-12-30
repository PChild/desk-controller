# Toggles movie mode through the helper on this PC. Neither the ESP32 nor the
# network is needed; the helper updates the ESP32 afterwards if it can.
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "movie_mode_common.ps1")

# Longer than the slowest monitor dimming, so a busy helper is not restarted.
$ackTimeoutMs = 12000

# Ignore presses that arrive while an earlier press is still being handled.
$mutex = [Threading.Mutex]::new($false, "Local\DeskControllerMovieModeToggle")

try {
    $acquired = $mutex.WaitOne(0)
}
catch [Threading.AbandonedMutexException] {
    $acquired = $true
}

if (-not $acquired) {
    exit 0
}

try {
    $config = Get-MovieModeConfig
    $port = [int]$config.ListenPort

    foreach ($attempt in 1..2) {
        if ($null -eq (Get-MovieModeListenerPid -Port $port)) {
            Write-MovieModeLog "Toggle: helper is not running; starting it."
            Start-MovieModeHelper -Port $port
        }

        $reply = Send-MovieModeCommand `
            -Port $port `
            -Token ([string]$config.Token) `
            -Action "toggle" `
            -TimeoutMs $ackTimeoutMs

        if ($reply -eq "ack") {
            exit 0
        }

        # Hung, or an older version that does not know "toggle".
        Write-MovieModeLog "Toggle: no reply from the helper (attempt $attempt); restarting it."
        Stop-MovieModeHelper -Port $port
    }

    throw "The movie-mode helper did not respond. See $MovieModeLogFile"
}
catch {
    $message = $_.Exception.Message
    Write-MovieModeLog "Toggle failed: $message"

    # Launched from a Stream Deck there is no console, so show the error.
    try {
        [void](New-Object -ComObject WScript.Shell).Popup($message, 15, "Movie mode", 48)
    }
    catch {
        Write-Warning $message
    }

    exit 1
}
finally {
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
