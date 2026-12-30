# Desk Controller

CircuitPython project running on an [M5Stack AtomS3 Lite](https://circuitpython.org/board/m5stack_atoms3_lite/) for a TOPSKY standing desk using the [DewertOkin DH01.02](https://www.dewertokin.com/products/office/handsets/dh01/dh0102/) controller with three programmable memory positions.

The original desk handset remains connected and fully usable. The AtomS3 Lite provides an additional network interface for controlling the three saved positions.

## Hardware

### AtomS3 Lite → desk

| AtomS3 Lite | Desk   | Function       |
| ----------- | ------ | -------------- |
| `D5`        | Line A | Control line A |
| `D6`        | Line B | Control line B |
| `D7`        | Line C | Control line C |
| `GND`       | GND    | Common ground  |

The ESP32 emulates handset button presses by pulling the control lines LOW. The lines are normally left high-impedance.

### Command encoding

| Command |  A |  B |  C |
| ------- | -: | -: | -: |
| Stand   |  1 |  0 |  0 |
| Stow    |  1 |  1 |  0 |
| Sit     |  0 |  1 |  0 |
| Idle    |  1 |  1 |  1 |

## Project structure

```text
desk-controller/
├── src/
│   ├── code.py            # CircuitPython entry point
│   ├── boot.py            # OTA filesystem and USB recovery setup
│   ├── app.py             # Application/main loop
│   ├── desk.py            # Desk hardware interface
│   ├── button.py          # AtomS3 Lite button
│   ├── movie_mode.py      # Windows movie-mode command sender
│   ├── pc_status.py       # Asks the PC whether it is awake
│   ├── status_led.py      # RGB status LED
│   ├── wake_on_lan.py     # Wake-on-LAN magic packet sender
│   ├── wifi_manager.py    # Wi-Fi, mDNS and HTTP server
│   ├── index.html         # Web interface
│   ├── icon.png           # Icon for browser tabs and home screens
│   ├── settings.toml.example
│   └── lib/               # CircuitPython libraries
│
├── tools/
│   ├── movie_mode_toggle.bat          # Stream Deck button
│   ├── install_movie_mode_agent.bat   # Installs or restarts the helper
│   ├── stow_and_sleep.bat             # Stow the desk, then sleep the PC
│   ├── deploy_wifi.py                 # Deploy over Wi-Fi
│   ├── deploy.py                      # Deploy over USB
│   ├── requirements.txt               # CircuitPython libraries used
│   └── movie_mode/                    # Used by the two movie-mode .bat files
│       ├── movie_mode_agent_config.psd1.example
│       ├── movie_mode_toggle.ps1      # Toggles through the local helper
│       ├── install_movie_mode_agent.ps1
│       ├── movie_mode_supervisor.ps1  # Keeps the helper running
│       ├── movie_mode_agent.ps1       # Helper: overlays and brightness
│       ├── movie_mode_blackout.ps1    # One black overlay window
│       └── movie_mode_common.ps1      # Shared functions
└── README.md
```

## Web interface

The controller is normally available at:

```text
http://desk.local
```

The page shows whether the PC is awake. While a page is open, the ESP32 sends a
small UDP question to the movie-mode helper on the PC every few seconds. The PC
counts as awake when the helper answers, so it needs a signed-in user. After an
update, a browser can show its saved copy of the page once before the new one.

API endpoints:

```text
GET /api/status
GET /api/stand
GET /api/stow
GET /api/sit
GET /api/wake
GET /api/movie
GET /api/movie/on
GET /api/movie/off
GET /api/reboot            # requires X-Deploy-Token
```

## Reliability

The controller:

* Automatically reconnects to Wi-Fi, including when the router stops answering
  although the radio still reports a connection.
* Restarts itself after repeated reconnect or main-loop failures.
* Provides `desk.local` through mDNS.
* Uses a 30-second hardware watchdog.
* Releases desk outputs after errors.
* Prevents repeated commands with a five-second lockout.
* Keeps the AtomS3 Lite LED normally off.
* Uses the LED to indicate startup and controller status.

The original desk handset continues to work if the ESP32 is powered off or disconnected.

## Center button Wake-on-LAN

Pressing the AtomS3 Lite center button or selecting **Wake PC** in the web
interface sends a Wake-on-LAN magic packet. Set the target computer's MAC
address in `src/settings.toml`:

```toml
WOL_MAC_ADDRESS="AA:BB:CC:DD:EE:FF"
WOL_BROADCAST_ADDRESS="255.255.255.255"
WOL_PORT=9
```

The broadcast address and port are optional; the defaults shown above work on
many local networks. If the global broadcast is blocked by your router, use the
subnet broadcast address instead (for example, `192.168.1.255`). Wake-on-LAN
must also be enabled in the target computer's firmware and network-adapter
settings.

## Movie mode

Movie mode covers the configured Windows displays with borderless,
always-on-top black windows and dims their backlight. Windows keeps the displays
attached, so windows, icons and USB devices are not affected. Clicking either
blacked-out display ends movie mode, closes the overlays and resets the ESP32
toggle state. The web button does the same through a token-protected UDP command
from the ESP32 to a Windows helper.

The monitors are deliberately not turned off. Waking them over the video cable
(DDC/CI) takes several seconds and briefly disconnects them from Windows, and
not every connection supports it.

For dimming, the helper uses `msigd` to save each MSI monitor's brightness and
HDCR setting, apply the configured movie-mode values, and restore the saved ones
when movie mode exits. Add these values to the helper configuration:

```powershell
MsigdPath = "C:\Users\your-name\msigd\msigd.exe"
# Include only the monitors blacked out during movie mode.
BrightnessMonitors = @(2, 3)
MovieBrightness = 0
# Dynamic contrast (HDCR) darkens black screens further on some monitors.
MovieHdcr = $true
```

Monitor numbers come from `msigd.exe --list`. If restoring fails, the
helper keeps trying for a minute, and again when movie mode next ends or the
helper restarts.

1. In `tools/movie_mode/`, copy `movie_mode_agent_config.psd1.example` to
   `movie_mode_agent_config.psd1` and set the screen indexes, UDP port,
   and a private token. Screens are sorted by desktop position, so `@(0, 1)`
   means left and center even if Windows renumbers its display device names.
2. Add the matching computer address, port, and token to `src/settings.toml`:

```toml
MOVIE_MODE_HOST="192.168.1.151"
MOVIE_MODE_PORT=8765
MOVIE_MODE_TOKEN="use-the-same-private-token-here"
```

3. Double-click `tools\install_movie_mode_agent.bat`. It immediately starts the
   helper invisibly in the signed-in desktop session and adds it to that user's
   Windows startup. No terminal needs to remain open and no administrator
   prompt is required. It starts automatically at each future login.

The hidden supervisor restarts the helper automatically if it exits. Diagnostic
messages are written to `%TEMP%\desk_controller_movie_mode.log`.

Point the Stream Deck button at `tools\movie_mode_toggle.bat`. It talks to the
helper on the same PC, so it works even when the ESP32 or the network is down.
It starts the helper if it is not running, restarts it if it does not respond,
and shows a message if movie mode still cannot be toggled. The helper updates
the ESP32 state afterwards and logs a line if the ESP32 cannot be reached.

Run the installer again after changing the helper scripts or configuration; it
replaces and restarts the existing background process.

Other devices can use the ESP32 endpoints:

```text
http://desk.local/api/movie      # toggle
http://desk.local/api/movie/on   # enter movie mode
http://desk.local/api/movie/off  # leave movie mode
```

The ESP32 forgets its movie-mode state when it restarts and then assumes that
movie mode is off, so prefer the explicit `on` and `off` endpoints.

## Deploying code

`tools/deploy.py` deploys the contents of `src/` to the AtomS3 Lite's `CIRCUITPY` drive.

It is intended to be run from the project root:

```text
python tools/deploy.py
```

The deployment script:

* Copies only files intended for the ESP32.
* Does not deploy development files such as `tools/`, `stubs/`, `.git/`, or `settings.toml.example`.
* Removes files on the device that are no longer present in `src/`.
* Can detect unchanged files and avoid rewriting them.

### Dry run

Use `--dry-run` to see what would change without modifying the device:

```text
python tools/deploy.py --dry-run
```

This is useful for checking the deployment before actually changing the ESP32.

A typical workflow is:

```text
Edit in VS Code
      ↓
python tools/deploy.py --dry-run
      ↓
Review changes
      ↓
python tools/deploy.py
      ↓
ESP32 reloads
```


## Development


Edit files under `src/` and run the deployment script to synchronize files to the AtomS3 Lite.

Keep Wi-Fi credentials in `settings.toml`. Do not commit the real `settings.toml` to Git.

## Updating over Wi-Fi

The controller uses CircuitPython Web Workflow on port 8080 for authenticated
file uploads. Add these settings to `src/settings.toml`:

```toml
CIRCUITPY_WIFI_HOSTNAME="desk"
CIRCUITPY_WEB_API_PASSWORD="use-a-unique-random-password"
CIRCUITPY_WEB_API_PORT=8080
CIRCUITPY_WEB_INSTANCE_NAME="Desk Controller"
```

Web Workflow uses unencrypted HTTP on the local network. Use a unique password,
do not reuse an important password, and do not expose these ports to the
internet.

Enabling OTA requires one final USB deployment and a power cycle:

```text
python tools/deploy.py
```

After the ESP32 restarts, its USB `CIRCUITPY` drive normally stays hidden so the
Web Workflow can write to the filesystem. Future code and settings updates can
then be deployed with:

```text
python tools/deploy_wifi.py --dry-run
python tools/deploy_wifi.py
```

The Wi-Fi deploy compares `src/` with the files on the controller and uploads
only what is new or different. If anything changed, it restarts the controller,
so that changes to `settings.toml` take effect, and waits until it is back
online. If the connection drops, run it again to finish. `--all` uploads every
file. Files that were removed from `src/` stay on the controller. Use
`--host 192.168.1.123` if mDNS is unavailable. If you are changing the Web
Workflow password, pass the password currently on the device with
`--password CURRENT_PASSWORD` for that deployment.

For USB recovery, hold the AtomS3 Lite center button while powering it on or
resetting it. The `CIRCUITPY` drive will remain available for that boot. Release
the button and power-cycle again to return to Wi-Fi updates.

CircuitPython's browser editor is also available at `http://desk.local:8080/`;
use a blank username and the Web Workflow password.
