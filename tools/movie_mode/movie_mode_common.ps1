# Shared by the movie-mode scripts. Dot-source it; it only defines functions.
# Everything here must stay compatible with Windows PowerShell 5.1.

$MovieModeConfigPath = Join-Path $PSScriptRoot "movie_mode_agent_config.psd1"
$MovieModeSupervisorPath = Join-Path $PSScriptRoot "movie_mode_supervisor.ps1"
$MovieModePidFile = Join-Path ([IO.Path]::GetTempPath()) "desk_controller_movie_mode.pid"
$MovieModeLogFile = Join-Path ([IO.Path]::GetTempPath()) "desk_controller_movie_mode.log"

function Write-MovieModeLog {
    param([string]$Message)

    # Logging must never be the reason that movie mode fails.
    try {
        $log = Get-Item -LiteralPath $MovieModeLogFile -ErrorAction SilentlyContinue

        if ($null -ne $log -and $log.Length -gt 1MB) {
            Move-Item -LiteralPath $MovieModeLogFile -Destination "$MovieModeLogFile.old" -Force
        }

        $line = [DateTime]::Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + $Message
        Add-Content -LiteralPath $MovieModeLogFile -Value $line -Encoding UTF8
    }
    catch {
        Write-Warning $Message
    }
}

function Get-MovieModeConfig {
    param([string]$Path = $MovieModeConfigPath)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Missing configuration file: $Path"
    }

    $config = Import-PowerShellDataFile -LiteralPath $Path

    if ([string]::IsNullOrWhiteSpace([string]$config.Token)) {
        throw "Configure a non-empty Token in $Path"
    }

    if ($null -eq $config.ListenPort) {
        $config.ListenPort = 8765
    }

    return $config
}

function Get-MovieModeListenerPid {
    param([int]$Port)

    foreach ($line in & netstat.exe -ano -p udp) {
        if ($line -match "^\s*UDP\s+\S+:$Port\s+\S+\s+(\d+)\s*$") {
            return [int]$Matches[1]
        }
    }

    return $null
}

function Write-MovieModePidFile {
    # The start time guards against Windows reusing the PID after a reboot.
    $started = (Get-Process -Id $PID).StartTime.ToFileTimeUtc()
    Set-Content -LiteralPath $MovieModePidFile -Value @($PID, $started) -Encoding ASCII
}

function Stop-MovieModeHelper {
    param([int]$Port)

    $targets = @()
    $listenerPid = Get-MovieModeListenerPid -Port $Port

    if ($null -ne $listenerPid) {
        $listener = Get-Process -Id $listenerPid -ErrorAction SilentlyContinue

        if ($null -ne $listener) {
            if ($listener.Name -notin @("powershell", "pwsh")) {
                throw "UDP port $Port is in use by another program: $($listener.Name)"
            }

            $targets += $listener
        }
    }

    # A supervisor that is waiting to restart its agent has no listener.
    $recorded = @(Get-Content -LiteralPath $MovieModePidFile -ErrorAction SilentlyContinue)

    if ($recorded.Count -ge 2) {
        $process = Get-Process -Id ([int]$recorded[0]) -ErrorAction SilentlyContinue

        if (
            $null -ne $process -and
            $process.Id -ne $listenerPid -and
            $process.Name -in @("powershell", "pwsh") -and
            $process.StartTime.ToFileTimeUtc() -eq [long]$recorded[1]
        ) {
            $targets += $process
        }
    }

    foreach ($process in $targets) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        [void]$process.WaitForExit(5000)
    }

    Remove-Item -LiteralPath $MovieModePidFile -Force -ErrorAction SilentlyContinue
}

function Start-MovieModeHelper {
    param([int]$Port)

    Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -ArgumentList (
        '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' +
        $MovieModeSupervisorPath + '"'
    )

    # The agent binds the port only once it is ready for commands.
    $deadline = [DateTime]::UtcNow.AddSeconds(20)

    while ($null -eq (Get-MovieModeListenerPid -Port $Port)) {
        if ([DateTime]::UtcNow -ge $deadline) {
            throw "The helper did not start listening on UDP port $Port. See $MovieModeLogFile"
        }

        Start-Sleep -Milliseconds 250
    }
}

# Sends a command to the helper on this PC. Returns its reply, or $null when
# there is no reply in time.
function Send-MovieModeCommand {
    param(
        [int]$Port,
        [string]$Token,
        [string]$Action,
        [int]$TimeoutMs
    )

    $client = [Net.Sockets.UdpClient]::new()

    try {
        $client.Client.ReceiveTimeout = $TimeoutMs
        $client.Connect("127.0.0.1", $Port)
        $payload = [Text.Encoding]::UTF8.GetBytes($Token + ":" + $Action)
        [void]$client.Send($payload, $payload.Length)
        $remote = [Net.IPEndPoint]::new([Net.IPAddress]::Any, 0)
        return [Text.Encoding]::UTF8.GetString($client.Receive([ref]$remote))
    }
    catch {
        return $null
    }
    finally {
        $client.Dispose()
    }
}
