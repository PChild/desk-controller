import time


# Ask at most this often, no matter how many pages are open.
ASK_SECONDS = 2

# Call the PC asleep after this long without an answer.
SILENT_SECONDS = 3

# An answer counts as current for this long.
FRESH_SECONDS = 10


class PcStatus:
    """Finds out whether the PC is awake by asking its movie-mode helper.

    Nothing waits for the answer: check() collects answers to earlier
    questions, sends the next one and returns what is known so far.
    """

    def __init__(self, movie_mode):

        self.movie_mode = movie_mode

        self.sock = None
        self.pool = None

        self.last_asked = None
        self.last_answer = None
        self.silent_since = None

        self.buffer = bytearray(16)


    def check(self, pool):

        """Returns True (awake), False (asleep) or None (not known yet)."""

        if (
            pool is None
            or
            not self.movie_mode.configured()
        ):

            return None


        now = time.monotonic()


        if pool is not self.pool:

            self.close()
            self.pool = pool


        self.collect(now)


        if (
            self.last_asked is None
            or
            now - self.last_asked >= ASK_SECONDS
        ):

            # After a pause, an old silence says nothing about now.
            if (
                self.last_asked is not None
                and
                now - self.last_asked > FRESH_SECONDS
            ):

                self.silent_since = None


            self.ask()

            self.last_asked = now


            if self.silent_since is None:

                self.silent_since = now


        if (
            self.silent_since is not None
            and
            now - self.silent_since
            >
            SILENT_SECONDS
        ):

            return False


        if (
            self.last_answer is not None
            and
            now - self.last_answer < FRESH_SECONDS
        ):

            return True


        return None


    def collect(self, now):

        if self.sock is None:

            return


        try:

            while self.sock.recvfrom_into(self.buffer)[0]:

                self.last_answer = now
                self.silent_since = None

        except OSError:

            # Nothing (more) has arrived.
            pass


    def ask(self):

        try:

            if self.sock is None:

                self.sock = self.pool.socket(
                    self.pool.AF_INET,
                    self.pool.SOCK_DGRAM
                )

                self.sock.setblocking(False)


            self.sock.sendto(
                (
                    self.movie_mode.token
                    + ":ping"
                ).encode("utf-8"),
                (
                    self.movie_mode.host,
                    self.movie_mode.port
                )
            )

        except OSError:

            # Expected while the PC is off. Start over with a new socket.
            self.close()


    def close(self):

        if self.sock is not None:

            try:

                self.sock.close()

            except OSError:

                pass


        self.sock = None
