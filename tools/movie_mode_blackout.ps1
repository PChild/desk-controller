param(
    [Parameter(Mandatory = $true)]
    [int]$ScreenIndex,

    [Parameter(Mandatory = $true)]
    [int]$AgentPort,

    [Parameter(Mandatory = $true)]
    [string]$Token
)

$ErrorActionPreference = "Stop"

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
    # Give immediate visual feedback while the controller closes both overlays.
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

[Windows.Forms.Application]::Run($form)
