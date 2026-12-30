# Listens for movie-mode commands. Movie mode covers the configured screens with
# black overlays, which catch the click that ends it, and dims the backlight.
#
# Commands are UDP datagrams of the form "<token>:<action>":
#   off     black out the screens, i.e. enter movie mode (from the ESP32)
#   on      show the screens, i.e. leave movie mode (ESP32 or overlay click)
#   toggle  switch modes; answered with "ack" (from movie_mode_toggle.ps1)
#   ping    answered with "pong", so that the ESP32 can tell that the PC is awake
param(
    [string]$ConfigPath = "$PSScriptRoot\movie_mode_agent_config.psd1"
)

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "movie_mode_common.ps1")

$config = Get-MovieModeConfig -Path $ConfigPath
$listenPort = [int]$config.ListenPort
$token = [string]$config.Token
$blackoutScript = Join-Path $PSScriptRoot "movie_mode_blackout.ps1"
$brightnessStateFile = Join-Path ([IO.Path]::GetTempPath()) "desk_controller_movie_brightness.json"
$msigdTimeoutMs = 2500

# How long to keep trying to restore the brightness.
$restoreSeconds = 60

$blackoutScreenIndexes = @(0, 1)
if ($null -ne $config.BlackoutScreenIndexes) {
    $blackoutScreenIndexes = @($config.BlackoutScreenIndexes)
}

$movieBrightness = 0
if ($null -ne $config.MovieBrightness) {
    $movieBrightness = [int]$config.MovieBrightness
}

# Dynamic contrast lowers the backlight further on some monitors.
$movieHdcr = $config.MovieHdcr -eq $true

$controllerUrl = "http://desk.local"
if ($config.ControllerUrl) {
    $controllerUrl = ([string]$config.ControllerUrl).TrimEnd("/")
}

if (-not (Test-Path -LiteralPath $blackoutScript)) {
    throw "Missing blackout script: $blackoutScript"
}

if ($blackoutScreenIndexes.Count -lt 1) {
    throw "Configure at least one screen in BlackoutScreenIndexes."
}

# Dimming is optional, so a missing msigd must not disable the overlays.
$msigdPath = [string]$config.MsigdPath
$brightnessMonitors = @($config.BrightnessMonitors | Where-Object { $null -ne $_ })

if (
    -not [string]::IsNullOrWhiteSpace($msigdPath) -and
    -not (Test-Path -LiteralPath $msigdPath)
) {
    Write-MovieModeLog "msigd was not found, so monitors will not be dimmed: $msigdPath"
    $msigdPath = ""
}

$script:movieModeOn = $false
$script:restoreUntil = [DateTime]::MinValue
$script:blackouts = @{}
$script:syncProcess = $null

function Remove-OrphanBlackouts {
    try {
        Get-CimInstance Win32_Process |
            Where-Object {
                $_.Name -in @("powershell.exe", "pwsh.exe") -and
                $_.CommandLine -match '(?i)-File\s+"?[^"]*movie_mode_blackout\.ps1'
            } |
            ForEach-Object {
                Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
            }
    }
    catch {
        # Standard users may not be allowed to read command lines. This cleanup
        # is optional and must not prevent the helper from running.
        Write-MovieModeLog "Could not check for orphaned overlays: $($_.Exception.Message)"
    }
}

function Start-Blackouts {
    foreach ($index in $blackoutScreenIndexes) {
        $existing = $script:blackouts[$index]

        if ($null -ne $existing -and -not $existing.HasExited) {
            continue
        }

        $script:blackouts[$index] = Start-Process `
            -FilePath "powershell.exe" `
            -WindowStyle Hidden `
            -PassThru `
            -ArgumentList (
                '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden ' +
                "-File `"$blackoutScript`" -ScreenIndex $index " +
                "-AgentPort $listenPort -Token `"$token`""
            )
    }
}

function Stop-Blackouts {
    foreach ($process in $script:blackouts.Values) {
        if (-not $process.HasExited) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        }
    }

    $script:blackouts = @{}
}

# Runs msigd with a time limit, so a stuck USB call cannot hang the helper.
function Invoke-Msigd {
    param([string]$Arguments)

    $info = [Diagnostics.ProcessStartInfo]::new($msigdPath, $Arguments)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $process = [Diagnostics.Process]::Start($info)

    try {
        $output = $process.StandardOutput.ReadToEndAsync()

        if (-not $process.WaitForExit($msigdTimeoutMs)) {
            $process.Kill()
            throw "msigd did not finish within $msigdTimeoutMs ms"
        }

        if ($process.ExitCode -ne 0) {
            throw "msigd exited with code $($process.ExitCode)"
        }

        return $output.Result
    }
    finally {
        $process.Dispose()
    }
}

# Maps the USB path of each MSI monitor to its current msigd number. The numbers
# can shift when a monitor or its USB cable is disconnected.
function Get-MsigdMonitors {
    $monitors = @{}

    foreach ($line in (Invoke-Msigd "--list") -split "`r?`n") {
        if ($line -match '^\s*(\d+),.*,(\\\\\?\\.+?)\s*$') {
            $monitors[$Matches[2]] = $Matches[1]
        }
    }

    return $monitors
}

function Get-MonitorSettings {
    param([string]$Monitor)

    $output = Invoke-Msigd "--monitor $Monitor --numeric --filter brightness,hdcr --query"
    $brightness = [regex]::Match($output, '(?im)^\s*brightness\s*:\s*(\d+)')
    $hdcr = [regex]::Match($output, '(?im)^\s*hdcr\s*:\s*(\w+)')

    if (-not $brightness.Success) {
        throw "brightness was not present in msigd output"
    }

    return [pscustomobject]@{
        Brightness = [int]$brightness.Groups[1].Value
        # Not every model has HDCR. Numeric output may show it as 0 or 1.
        Hdcr = if ($hdcr.Success) { $hdcr.Groups[1].Value -in @("on", "1", "001") } else { $null }
    }
}

function Set-MovieBrightness {
    if ([string]::IsNullOrWhiteSpace($msigdPath) -or $brightnessMonitors.Count -eq 0) {
        return
    }

    # An existing file holds the real values from an earlier failed restore.
    $saved = @{}

    if (Test-Path -LiteralPath $brightnessStateFile) {
        (Get-Content -LiteralPath $brightnessStateFile -Raw | ConvertFrom-Json).PSObject.Properties |
            ForEach-Object { $saved[$_.Name] = $_.Value }
    }

    $known = Get-MsigdMonitors

    foreach ($monitor in $brightnessMonitors) {
        try {
            $path = $known.Keys | Where-Object { $known[$_] -eq [string]$monitor }

            if (-not $path) {
                throw "msigd does not list it"
            }

            if (-not $saved.ContainsKey($path)) {
                # Save before dimming, so that a crash cannot lose the values.
                $saved[$path] = Get-MonitorSettings $monitor
                $saved | ConvertTo-Json -Compress |
                    Set-Content -LiteralPath $brightnessStateFile -Encoding UTF8
            }

            [void](Invoke-Msigd "--monitor $monitor --brightness $movieBrightness")

            # Last, because dynamic contrast can block brightness changes.
            if ($movieHdcr -and $saved[$path].Hdcr -eq $false) {
                [void](Invoke-Msigd "--monitor $monitor --hdcr on")
            }
        }
        catch {
            Write-MovieModeLog "Could not dim monitor ${monitor}: $($_.Exception.Message)"
        }
    }
}

# Returns $true when nothing is left to restore.
function Restore-MonitorBrightness {
    if (
        [string]::IsNullOrWhiteSpace($msigdPath) -or
        -not (Test-Path -LiteralPath $brightnessStateFile)
    ) {
        return $true
    }

    try {
        $saved = Get-Content -LiteralPath $brightnessStateFile -Raw | ConvertFrom-Json
    }
    catch {
        Write-MovieModeLog "Discarded unreadable brightness state: $($_.Exception.Message)"
        Remove-Item -LiteralPath $brightnessStateFile -Force
        return $true
    }

    $restored = $true
    $known = @{}

    try {
        $known = Get-MsigdMonitors
    }
    catch {
        $script:restoreError = "Could not restore brightness: $($_.Exception.Message)"
        return $false
    }

    foreach ($property in $saved.PSObject.Properties) {
        try {
            # Older versions saved the monitor number and only the brightness.
            $monitor = if ($property.Name -match '^\d+$') { $property.Name } else { $known[$property.Name] }
            $wanted = $property.Value

            if ($wanted -isnot [pscustomobject]) {
                $wanted = [pscustomobject]@{ Brightness = [int]$wanted; Hdcr = $null }
            }

            if (-not $monitor) {
                throw "a dimmed monitor is not connected over USB"
            }

            # First, because dynamic contrast can block brightness changes.
            if ($wanted.Hdcr -eq $false) {
                [void](Invoke-Msigd "--monitor $monitor --hdcr off")
            }

            [void](Invoke-Msigd "--monitor $monitor --brightness $($wanted.Brightness)")
            $now = Get-MonitorSettings $monitor

            if (
                $now.Brightness -ne $wanted.Brightness -or
                ($wanted.Hdcr -eq $false -and $now.Hdcr)
            ) {
                throw "monitor $monitor did not take over its old settings"
            }
        }
        catch {
            # Keep the values, so that the next attempt can use them.
            $script:restoreError = "Could not restore brightness: $($_.Exception.Message)"
            $restored = $false
        }
    }

    if ($restored) {
        Remove-Item -LiteralPath $brightnessStateFile -Force
    }

    return $restored
}

# Makes one attempt to restore the brightness. The main loop repeats it, because
# msigd sometimes fails for a moment.
function Step-Restore {
    if ($script:movieModeOn -or $script:restoreUntil -eq [DateTime]::MinValue) {
        return
    }

    if (Restore-MonitorBrightness) {
        $script:restoreUntil = [DateTime]::MinValue
    }
    elseif ([DateTime]::UtcNow -gt $script:restoreUntil) {
        $script:restoreUntil = [DateTime]::MinValue
        Write-MovieModeLog $script:restoreError
    }
}

function Start-Restore {
    $script:restoreUntil = [DateTime]::UtcNow.AddSeconds($restoreSeconds)
    Step-Restore
}

# Tells the ESP32 the new state in the background. It answers with a matching
# "on" or "off" command, which changes nothing because the state already fits.
function Start-ControllerSync {
    $state = if ($script:movieModeOn) { "on" } else { "off" }

    # A late, outdated update must not undo the newest state.
    if ($null -ne $script:syncProcess -and -not $script:syncProcess.HasExited) {
        Stop-Process -Id $script:syncProcess.Id -Force -ErrorAction SilentlyContinue
    }

    try {
        $script:syncProcess = Start-Process `
            -FilePath "curl.exe" `
            -WindowStyle Hidden `
            -PassThru `
            -ArgumentList "-s -f -o NUL --max-time 8 $controllerUrl/api/movie/$state"

        # Without this, Windows PowerShell does not keep the exit code.
        [void]$script:syncProcess.Handle
    }
    catch {
        $script:syncProcess = $null
        Write-MovieModeLog "Could not start the controller update: $($_.Exception.Message)"
    }
}

function Complete-ControllerSync {
    if ($null -eq $script:syncProcess -or -not $script:syncProcess.HasExited) {
        return
    }

    if ($script:syncProcess.ExitCode -ne 0) {
        Write-MovieModeLog (
            "Movie mode changed, but $controllerUrl could not be updated " +
            "(curl exit code $($script:syncProcess.ExitCode); 6 = name not found, " +
            "7 or 28 = not reachable)."
        )
    }

    $script:syncProcess = $null
}

function Enter-MovieMode {
    $wasOn = $script:movieModeOn
    $script:movieModeOn = $true
    Start-Blackouts

    if (-not $wasOn) {
        try {
            Set-MovieBrightness
        }
        catch {
            Write-MovieModeLog "Could not dim the monitors: $($_.Exception.Message)"
        }

        Write-MovieModeLog "Movie mode on."
    }
}

function Exit-MovieMode {
    $wasOn = $script:movieModeOn
    $script:movieModeOn = $false
    Stop-Blackouts
    Start-Restore

    if ($wasOn) {
        Write-MovieModeLog "Movie mode off."
    }
}

# Clean up after a helper that was interrupted during movie mode. The port is
# bound last, because an open port tells other scripts that the helper is ready.
Remove-OrphanBlackouts
Start-Restore

$udp = [Net.Sockets.UdpClient]::new($listenPort)

try {
    while ($true) {
        while (-not $udp.Client.Poll(1000000, [Net.Sockets.SelectMode]::SelectRead)) {
            Complete-ControllerSync

            try {
                Step-Restore
            }
            catch {
                Write-MovieModeLog "Restoring brightness failed: $($_.Exception.Message)"
            }
        }

        try {
            $remote = [Net.IPEndPoint]::new([Net.IPAddress]::Any, 0)
            $message = [Text.Encoding]::UTF8.GetString($udp.Receive([ref]$remote))
            $separator = $message.LastIndexOf(":")

            if ($separator -lt 1 -or $message.Substring(0, $separator) -cne $token) {
                Write-MovieModeLog "Ignored a command with an invalid token from $($remote.Address)."
                continue
            }

            $action = $message.Substring($separator + 1)
            $isLocal = [Net.IPAddress]::IsLoopback($remote.Address)

            if ($action -eq "ping") {
                $pong = [Text.Encoding]::UTF8.GetBytes("pong")
                [void]$udp.Send($pong, $pong.Length, $remote)
                continue
            }

            if ($action -eq "toggle") {
                # Answer first: a retry after a slow toggle would undo it.
                $ack = [Text.Encoding]::UTF8.GetBytes("ack")
                [void]$udp.Send($ack, $ack.Length, $remote)
                $action = if ($script:movieModeOn) { "on" } else { "off" }
            }

            if ($action -eq "off") {
                Enter-MovieMode
            }
            elseif ($action -eq "on") {
                Exit-MovieMode
            }
            else {
                Write-MovieModeLog "Ignored unknown action: $action"
                continue
            }

            # The ESP32 already knows about commands that it sent itself.
            if ($isLocal) {
                Start-ControllerSync
            }
        }
        catch {
            # One failed command must not take the helper down.
            Write-MovieModeLog "Command failed: $($_.Exception.Message)"
        }
    }
}
finally {
    $udp.Dispose()
    $script:movieModeOn = $false
    Stop-Blackouts
    Start-Restore
}
