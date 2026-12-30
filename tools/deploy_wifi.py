import argparse
import base64
import json
import re
import time
from http.client import HTTPException
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import Request, urlopen


SRC = Path(__file__).parent.parent / "src"
SETTINGS = SRC / "settings.toml"

EXCLUDE = {
    ".git",
    ".gitignore",
    "__pycache__",
    ".DS_Store",
    "settings.toml.example",
}


def read_setting(name, default=None):

    text = SETTINGS.read_text(encoding="utf-8")
    match = re.search(
        r"^\s*" + re.escape(name) + r"\s*=\s*(?:\"([^\"]*)\"|'([^']*)'|([^#\r\n]+))",
        text,
        re.MULTILINE,
    )

    if not match:
        return default

    return next(
        value.strip()
        for value in match.groups()
        if value is not None
    )


def should_skip(path):

    return any(part in EXCLUDE for part in path.parts)


def api_request(url, password, method="GET", data=None, headers=None, timeout=15):

    auth = base64.b64encode(
        (":" + password).encode("utf-8")
    ).decode("ascii")

    request_headers = {
        "Authorization": "Basic " + auth,
    }
    request_headers.update(headers or {})

    request = Request(
        url,
        data=data,
        headers=request_headers,
        method=method,
    )

    # The board drops connections now and then, for example while it reloads.
    # Every request here can safely be repeated.
    for attempt in range(4):

        try:
            with urlopen(request, timeout=timeout) as response:
                return response.read()

        except HTTPError:
            raise

        except (OSError, HTTPException):

            if attempt == 3:
                raise

            time.sleep(attempt + 1)


def device_url(base_url, relative, directory=False):

    path = quote(relative.as_posix(), safe="/")

    if directory and not path.endswith("/"):
        path += "/"

    return base_url + "/fs/" + path


READ_ONLY_MESSAGE = (
    "Device filesystem is read-only; power-cycle without exposing USB storage"
)


def list_directory(base_url, password, directory):
    """Returns {name: size} of the files, or {} if there is no directory."""

    url = base_url + "/fs/"

    if directory != Path("."):
        url = device_url(base_url, directory, directory=True)

    try:
        listing = json.loads(
            api_request(url, password, headers={"Accept": "application/json"})
        )
    except HTTPError as error:
        if error.code == 404:
            return {}
        raise

    # CircuitPython 8 returned only the list of files.
    if isinstance(listing, dict):

        if not listing.get("writable", True):
            raise SystemExit(READ_ONLY_MESSAGE)

        listing = listing["files"]

    return {
        entry["name"]: entry["file_size"]
        for entry in listing
        if not entry["directory"]
    }


def find_changes(base_url, password, files):
    """Returns the files that are missing or different on the device."""

    sizes = {
        directory: list_directory(base_url, password, directory)
        for directory in sorted({relative.parent for relative in files})
    }
    changed = []

    for relative in files:

        content = (SRC / relative).read_bytes()
        size = sizes[relative.parent].get(relative.name)

        # Reading a file back is much cheaper than writing it to flash.
        if size != len(content) or content != api_request(
            device_url(base_url, relative), password
        ):
            changed.append((relative, "new" if size is None else "changed"))

    return changed


def ensure_directories(base_url, password, files):

    directories = sorted(
        {
            parent
            for relative in files
            for parent in relative.parents
            if parent != Path(".")
        },
        key=lambda path: len(path.parts),
    )

    for directory in directories:

        try:
            api_request(
                device_url(base_url, directory, directory=True),
                password,
                method="PUT",
                data=b"",
            )
        except HTTPError as error:
            # Existing directories may be reported as conflict by some
            # CircuitPython versions.
            if error.code != 409:
                raise


def reboot_application(host, token):

    url = "http://" + host + "/api/reboot"
    deadline = time.monotonic() + 20
    last_error = None

    while time.monotonic() < deadline:

        try:
            request = Request(
                url,
                headers={"X-Deploy-Token": token},
            )

            with urlopen(request, timeout=3) as response:
                response.read()

            print("Restarting the controller")
            return True

        except (HTTPError, URLError, TimeoutError, OSError) as error:
            last_error = error
            time.sleep(1)

    raise RuntimeError(
        "Files uploaded, but the controller could not be rebooted: "
        + str(last_error)
    )


def wait_until_online(host):
    """Waits until the restarted application answers again."""

    # An answer from before the restart must not count.
    time.sleep(4)
    deadline = time.monotonic() + 60

    while time.monotonic() < deadline:

        try:
            with urlopen("http://" + host + "/api/status", timeout=3) as response:
                json.loads(response.read())

            print("Controller is back online.")
            return

        except (OSError, HTTPException, ValueError):
            time.sleep(1)

    raise SystemExit(
        "The files were uploaded, but the controller has not come back. "
        "Check http://{}:8080/cp/serial/ for errors.".format(host)
    )


def main():

    parser = argparse.ArgumentParser(
        description="Deploy CircuitPython files over Wi-Fi"
    )
    parser.add_argument(
        "--host",
        default=None,
        help="controller hostname or IP (default: CIRCUITPY_WIFI_HOSTNAME.local)",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=None,
        help="Web Workflow port (default: setting or 8080)",
    )
    parser.add_argument(
        "--password",
        default=None,
        help="current device Web Workflow password (default: local setting)",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="show what would change without uploading",
    )
    parser.add_argument(
        "--all",
        action="store_true",
        help="upload every file, even if it is unchanged",
    )
    parser.add_argument(
        "--no-reboot",
        action="store_true",
        help="upload files without requesting a hard reset",
    )
    args = parser.parse_args()

    if not SETTINGS.exists():
        raise SystemExit("Missing src/settings.toml")

    hostname = read_setting("CIRCUITPY_WIFI_HOSTNAME", "desk")
    host = args.host or (hostname + ".local")
    port = args.port or int(read_setting("CIRCUITPY_WEB_API_PORT", "8080"))
    configured_password = read_setting("CIRCUITPY_WEB_API_PASSWORD")
    password = args.password or configured_password

    if not configured_password:
        raise SystemExit("Set CIRCUITPY_WEB_API_PASSWORD in src/settings.toml")

    files = [
        path.relative_to(SRC)
        for path in SRC.rglob("*")
        if path.is_file() and not should_skip(path.relative_to(SRC))
    ]

    # Every upload can make the application reload. Send the files that others
    # need first, and the ones that start the application last.
    files.sort(
        key=lambda path: (
            path.name == "code.py",
            path.name == "app.py",
            path.parts[0] != "lib",
            path.as_posix(),
        )
    )

    base_url = "http://{}:{}".format(host, port)

    print("Source:", SRC)
    print("Device:", base_url)

    try:
        if args.all:
            changes = [(relative, "forced") for relative in files]
        else:
            changes = find_changes(base_url, password, files)

        print(
            "{} of {} files to upload".format(len(changes), len(files))
        )

        if not args.dry_run and changes:
            ensure_directories(
                base_url, password, [relative for relative, _ in changes]
            )

        for relative, reason in changes:

            print(
                " ",
                "WOULD UPLOAD" if args.dry_run else "UPLOAD",
                relative.as_posix(),
                "(" + reason + ")",
            )

            if not args.dry_run:
                api_request(
                    device_url(base_url, relative),
                    password,
                    method="PUT",
                    data=(SRC / relative).read_bytes(),
                    headers={"Content-Type": "application/octet-stream"},
                    timeout=30,
                )

    except HTTPError as error:
        if error.code == 401:
            raise SystemExit("Authentication failed; check the Web Workflow password")
        if error.code == 409:
            raise SystemExit(READ_ONLY_MESSAGE)
        raise

    except (OSError, HTTPException) as error:
        raise SystemExit(
            "Lost contact with the controller: {}. Run this again; it "
            "continues with the files that still differ.".format(error)
        )

    if args.dry_run:
        return

    if not changes:
        print("The controller is already up to date.")
        return

    if not args.no_reboot:
        # The application reload sees the newly uploaded setting, while the
        # Web Workflow may still authenticate with the old setting until the
        # hard reset. These differ when rotating the password.
        if reboot_application(host, configured_password):
            wait_until_online(host)

    print("Deploy complete.")


if __name__ == "__main__":
    main()
