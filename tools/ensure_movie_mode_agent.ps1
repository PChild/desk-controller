$ErrorActionPreference = "Stop"

$supervisorPath = Join-Path $PSScriptRoot "movie_mode_supervisor.ps1"
$pidFile = Join-Path `
    ([IO.Path]::GetTempPath()) `
    "desk_controller_movie_mode.pid"

function Test-MovieModeListener {
    foreach ($line in & netstat.exe -ano -p udp) {
        if ($line -match '^\s*UDP\s+\S+:8765\s+\S+\s+(\d+)\s*$') {
            return $true
        }
    }

    return $false
}

if (Test-MovieModeListener) {
    return
}

if (Test-Path -LiteralPath $pidFile) {
    $stalePid = [int](
        Get-Content `
            -LiteralPath $pidFile `
            -ErrorAction SilentlyContinue
    )

    $staleProcess = Get-Process `
        -Id $stalePid `
        -ErrorAction SilentlyContinue

    if (
        $null -ne $staleProcess -and
        $staleProcess.Name -in @("powershell", "pwsh")
    ) {
        Stop-Process `
            -Id $stalePid `
            -Force `
            -ErrorAction SilentlyContinue
    }

    Remove-Item `
        -LiteralPath $pidFile `
        -Force `
        -ErrorAction SilentlyContinue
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

do {
    Start-Sleep -Milliseconds 250
}
while (
    -not (Test-MovieModeListener) -and
    [DateTime]::UtcNow -lt $deadline
)

if (-not (Test-MovieModeListener)) {
    throw "Movie-mode helper did not start listening on UDP port 8765."
}
