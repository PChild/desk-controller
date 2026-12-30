param(
    [Parameter(Mandatory = $true)]
    [int]$ScreenIndex,

    [Parameter(Mandatory = $true)]
    [int]$AgentPort,

    [Parameter(Mandatory = $true)]
    [string]$Token
)

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "movie_mode_common.ps1")

# This window is hidden, so errors are only visible in the log.
trap {
    Write-MovieModeLog "Overlay for screen $ScreenIndex failed: $($_.Exception.Message)"
    exit 1
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$screens = @(
    [Windows.Forms.Screen]::AllScreens |
        Sort-Object {
            $_.Bounds.Left
        }, {
            $_.Bounds.Top
        }
)

$screen = $screens[$ScreenIndex]

if ($null -eq $screen) {
    throw "Screen index not found: $ScreenIndex"
}

$form = [Windows.Forms.Form]::new()
$form.BackColor = [Drawing.Color]::Black
$form.FormBorderStyle = [Windows.Forms.FormBorderStyle]::None
$form.StartPosition = [Windows.Forms.FormStartPosition]::Manual
$form.Bounds = $screen.Bounds
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.Cursor = [Windows.Forms.Cursors]::Hand

$form.Add_Click({
    $timer.Stop()

    # Give immediate visual feedback while the controller closes the overlays.
    $form.Hide()

    try {
        $client = [Net.Sockets.UdpClient]::new()
        $payload = [Text.Encoding]::UTF8.GetBytes(
            $Token + ":on"
        )

        [void]$client.Send(
            $payload,
            $payload.Length,
            "127.0.0.1",
            $AgentPort
        )

    }
    finally {
        if ($null -ne $client) {
            $client.Dispose()
        }

        $form.Close()
    }
})

# If Windows drops this screen, it would move the overlay onto another one.
$device = $screen.DeviceName
$timer = [Windows.Forms.Timer]::new()
$timer.Interval = 250
$script:pointer = [Windows.Forms.Cursor]::Position
$script:pointerMoved = [DateTime]::UtcNow
$script:pointerHidden = $false
$timer.Add_Tick({
    $current = [Windows.Forms.Screen]::AllScreens |
        Where-Object { $_.DeviceName -eq $device }

    if ($null -eq $current) {
        $form.Hide()
    }
    elseif ($form.Bounds -ne $current.Bounds) {
        $form.Bounds = $current.Bounds
    }

    if ($null -ne $current -and -not $form.Visible) {
        $form.Show()
    }

    # Hide a resting mouse pointer; it reappears when the mouse moves.
    $position = [Windows.Forms.Cursor]::Position

    if ($position -ne $script:pointer) {
        $script:pointer = $position
        $script:pointerMoved = [DateTime]::UtcNow
    }

    $resting = ([DateTime]::UtcNow - $script:pointerMoved).TotalSeconds -gt 2

    if ($resting -and -not $script:pointerHidden) {
        [Windows.Forms.Cursor]::Hide()
        $script:pointerHidden = $true
    }
    elseif (-not $resting -and $script:pointerHidden) {
        [Windows.Forms.Cursor]::Show()
        $script:pointerHidden = $false
    }
})
$timer.Start()

[Windows.Forms.Application]::Run($form)
