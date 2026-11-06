$ErrorActionPreference = "Stop"

$agentPath = Join-Path $PSScriptRoot "movie_mode_agent.ps1"
$supervisorPath = Join-Path $PSScriptRoot "movie_mode_supervisor.ps1"
$configPath = Join-Path $PSScriptRoot "movie_mode_agent_config.psd1"
$pidFile = Join-Path `
    ([IO.Path]::GetTempPath()) `
    "desk_controller_movie_mode.pid"

if (-not (Test-Path -LiteralPath $configPath)) {
    throw "Missing agent configuration: $configPath"
}

if (-not (Test-Path -LiteralPath $supervisorPath)) {
    throw "Missing agent supervisor: $supervisorPath"
}

# Start the helper invisibly at each login in this user's interactive desktop.
$runCommand = (
    'powershell.exe -NoProfile -ExecutionPolicy Bypass ' +
    '-WindowStyle Hidden -File "' +
    $supervisorPath +
    '"'
)

$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"

if (-not (Test-Path -LiteralPath $runKey)) {
    New-Item -Path $runKey -Force | Out-Null
}

Set-ItemProperty `
    -LiteralPath $runKey `
    -Name "DeskControllerMovieMode" `
    -Value $runCommand

if (Test-Path -LiteralPath $pidFile) {
    $existingPid = [int](
        Get-Content `
            -LiteralPath $pidFile `
            -ErrorAction SilentlyContinue
    )

    $existingProcess = Get-Process `
        -Id $existingPid `
        -ErrorAction SilentlyContinue

    if (
        $null -ne $existingProcess -and
        $existingProcess.Name -in @("powershell", "pwsh")
    ) {
        Stop-Process `
            -Id $existingPid `
            -Force

        $existingProcess.WaitForExit(5000)
    }

    Remove-Item `
        -LiteralPath $pidFile `
        -Force `
        -ErrorAction SilentlyContinue
}

# Older helper versions did not write a PID file. Detect a legacy instance by
# its UDP listener so it cannot silently block the updated helper from binding.
$legacyListenerPid = $null

foreach ($line in & netstat.exe -ano -p udp) {
    if ($line -match '^\s*UDP\s+\S+:8765\s+\S+\s+(\d+)\s*$') {
        $legacyListenerPid = [int]$Matches[1]
        break
    }
}

if ($null -ne $legacyListenerPid) {
    $legacyProcess = Get-Process `
        -Id $legacyListenerPid `
        -ErrorAction SilentlyContinue

    if (
        $null -eq $legacyProcess -or
        $legacyProcess.Name -notin @("powershell", "pwsh")
    ) {
        throw "UDP port 8765 is in use by a process other than the movie-mode helper."
    }

    Stop-Process `
        -Id $legacyListenerPid `
        -Force

    $legacyProcess.WaitForExit(5000)
}

Start-Process `
    -FilePath "powershell.exe" `
    -ArgumentList @(
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-WindowStyle",
        "Hidden",
        "-File",
        $supervisorPath
    ) `
    -WindowStyle Hidden

$deadline = [DateTime]::UtcNow.AddSeconds(10)
$agentProcess = $null

do {
    Start-Sleep -Milliseconds 250

    if (Test-Path -LiteralPath $pidFile) {
        $startedPid = [int](
            Get-Content `
                -LiteralPath $pidFile `
                -ErrorAction SilentlyContinue
        )

        $agentProcess = Get-Process `
            -Id $startedPid `
            -ErrorAction SilentlyContinue
    }
}
while ($null -eq $agentProcess -and [DateTime]::UtcNow -lt $deadline)

if ($null -eq $agentProcess) {
    throw "Agent did not remain running after hidden startup."
}

Write-Host "Movie Mode agent installed in per-user startup and listening on UDP port 8765."
