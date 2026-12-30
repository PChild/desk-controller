import os
import time

import wifi
import socketpool
import mdns

from adafruit_httpserver import (
    Server,
    FileResponse,
    Response,
    JSONResponse,
)


CHECK_SECONDS = 10

CONNECT_TIMEOUT = 10

# The radio can report "connected" while no traffic passes, so also ping the
# router now and then.
PING_SECONDS = 60

MAX_FAILED_PINGS = 3

# Restart the board when reconnecting keeps failing.
MAX_FAILED_RECONNECTS = 6


class WifiManager:

    def __init__(self, app):

        self.app = app

        self.hostname = os.getenv(
            "CIRCUITPY_HOSTNAME",
            "desk"
        )

        self.server = None
        self.pool = None
        self.mdns_server = None

        self.server_address = None

        self.last_check = 0
        self.last_ping = 0
        self.gateway_answers = False
        self.failed_pings = 0
        self.failed_reconnects = 0


    def connect(self):

        self.connect_wifi()

        self.start_mdns()

        self.start_server()


    def connect_wifi(self):

        if wifi.radio.connected:

            return


        ssid = os.getenv(
            "CIRCUITPY_WIFI_SSID"
        )

        password = os.getenv(
            "CIRCUITPY_WIFI_PASSWORD"
        )


        # One bounded attempt; poll() tries again. Waiting here forever would
        # stop the button and the watchdog feed.

        print(
            "Connecting WiFi..."
        )


        wifi.radio.connect(
            ssid,
            password,
            timeout=CONNECT_TIMEOUT
        )


        print(
            "Connected:",
            wifi.radio.ipv4_address
        )


    def start_mdns(self):

        # Keep the first instance across reconnects. CircuitPython allows only
        # one, and it follows Wi-Fi changes by itself.

        if self.mdns_server is not None:

            return


        try:

            self.mdns_server = mdns.Server(
                wifi.radio
            )

            self.mdns_server.hostname = (
                self.hostname
            )


            print(
                "mDNS:",
                self.hostname
                +
                ".local"
            )


        except Exception as e:

            print(
                "mDNS failed:",
                e
            )


    def start_server(self):

        self.pool = socketpool.SocketPool(
            wifi.radio
        )


        http_debug = (
            os.getenv(
                "HTTP_DEBUG",
                "false"
            ).lower()
            ==
            "true"
        )


        address = str(
            wifi.radio.ipv4_address
        )


        # Never pass a root path here. It would let everyone on the network
        # download every file, including the passwords in settings.toml.

        server = Server(
            self.pool,
            debug=http_debug
        )


        self.routes(server)


        server.start(
            address,
            80
        )


        # Only keep a server that really started, so that poll() retries.

        self.server = server
        self.server_address = address


        print(
            "HTTP running"
        )


    def routes(self, server):

        @server.route("/")
        def home(request):

            with open(
                "/index.html",
                "r"
            ) as f:

                return Response(
                    request,
                    f.read(),
                    # Browsers show their saved copy at once and
                    # fetch a new one in the background.
                    headers={
                        "Cache-Control":
                            "max-age=0, stale-while-revalidate=2592000"
                    },
                    content_type="text/html"
                )


        # Some browsers ask for favicon.ico whatever the page says.

        @server.route("/icon.png")
        @server.route("/favicon.ico")
        def icon(request):

            return FileResponse(
                request,
                "icon.png",
                "/",
                headers={
                    "Cache-Control": "max-age=2592000"
                },
                content_type="image/png"
            )


        @server.route(
            "/api/status"
        )
        def status(request):

            return JSONResponse(
                request,
                self.app.status()
            )


        @server.route(
            "/api/stand"
        )
        def stand(request):

            return self.command(
                request,
                "stand"
            )


        @server.route(
            "/api/stow"
        )
        def stow(request):

            return self.command(
                request,
                "stow"
            )


        @server.route(
            "/api/sit"
        )
        def sit(request):

            return self.command(
                request,
                "sit"
            )


        @server.route(
            "/api/wake"
        )
        def wake(request):

            ok, message = self.app.wake_on_lan.send(
                self.pool
            )


            return JSONResponse(
                request,
                {
                    "success": ok,
                    "message": message
                }
            )


        @server.route(
            "/api/movie"
        )
        def movie(request):

            return self.movie_mode(
                request,
                None
            )


        @server.route(
            "/api/movie/on"
        )
        def movie_on(request):

            return self.movie_mode(
                request,
                True
            )


        @server.route(
            "/api/movie/off"
        )
        def movie_off(request):

            return self.movie_mode(
                request,
                False
            )


        @server.route(
            "/api/reboot"
        )
        def reboot(request):

            expected = os.getenv(
                "CIRCUITPY_WEB_API_PASSWORD"
            )

            supplied = request.headers.get(
                "X-Deploy-Token"
            )

            if (
                not expected
                or
                supplied != expected
            ):

                return JSONResponse(
                    request,
                    {
                        "success": False,
                        "message": "Invalid deploy token"
                    },
                    status=(401, "Unauthorized")
                )


            self.app.request_reset()


            return JSONResponse(
                request,
                {
                    "success": True,
                    "message": "Reboot scheduled"
                }
            )


    def command(
        self,
        request,
        command
    ):

        ok, msg = self.app.desk.press(
            command
        )


        return JSONResponse(
            request,
            {
                "success": ok,
                "message": msg
            }
        )


    def movie_mode(
        self,
        request,
        enabled
    ):

        if enabled is None:

            ok, message = (
                self.app.movie_mode.toggle(
                    self.pool
                )
            )

        else:

            ok, message = (
                self.app.movie_mode.set_enabled(
                    self.pool,
                    enabled
                )
            )


        return JSONResponse(
            request,
            {
                "success": ok,
                "message": message,
                "movie_mode_enabled": (
                    self.app.movie_mode.enabled
                )
            }
        )


    def reconnect(self, restart_wifi):

        print(
            "Reconnecting WiFi"
        )


        try:

            if self.server is not None:

                self.server.stop()

        except Exception:

            pass


        self.server = None
        self.server_address = None


        if restart_wifi:

            try:

                wifi.radio.stop_station()

            except Exception:

                pass


        self.gateway_answers = False
        self.failed_pings = 0

        self.connect()


    def link_is_dead(self):

        now = time.monotonic()


        if now - self.last_ping < PING_SECONDS:

            return False


        self.last_ping = now


        try:

            answered = wifi.radio.ping(
                wifi.radio.ipv4_gateway,
                timeout=1
            ) is not None

        except Exception:

            answered = False


        if answered:

            self.gateway_answers = True
            self.failed_pings = 0

        elif self.gateway_answers:

            # Routers that never answer pings are not counted as failures.
            self.failed_pings += 1


        return self.failed_pings >= MAX_FAILED_PINGS


    def check_connection(self):

        connected = wifi.radio.connected

        dead = connected and self.link_is_dead()


        if (
            connected
            and
            not dead
            and
            self.server is not None
            and
            self.server_address == str(
                wifi.radio.ipv4_address
            )
        ):

            self.failed_reconnects = 0

            return


        try:

            self.reconnect(
                restart_wifi=dead or not connected
            )

            self.failed_reconnects = 0


        except Exception as e:

            self.failed_reconnects += 1

            print(
                "Reconnect failed:",
                e
            )


            if self.failed_reconnects >= MAX_FAILED_RECONNECTS:

                print(
                    "Restarting to recover the network"
                )

                self.app.request_reset()


    def poll(self):

        if (
            time.monotonic()
            -
            self.last_check
            >
            CHECK_SECONDS
        ):

            self.check_connection()

            self.last_check = time.monotonic()


        if self.server is not None:

            self.server.poll()
