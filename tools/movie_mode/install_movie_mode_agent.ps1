# Registers the movie-mode helper to start at login, then (re)starts it.
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "movie_mode_common.ps1")

$config = Get-MovieModeConfig
$port = [int]$config.ListenPort

# Start the helper invisibly at each login in this user's interactive desktop.
$runCommand = (
    'powershell.exe -NoProfile -ExecutionPolicy Bypass ' +
    '-WindowStyle Hidden -File "' + $MovieModeSupervisorPath + '"'
)
$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"

if (-not (Test-Path -LiteralPath $runKey)) {
    New-Item -Path $runKey -Force | Out-Null
}

Set-ItemProperty -LiteralPath $runKey -Name "DeskControllerMovieMode" -Value $runCommand

Stop-MovieModeHelper -Port $port
Start-MovieModeHelper -Port $port

Write-Host "Movie-mode helper installed at login and listening on UDP port $port."
