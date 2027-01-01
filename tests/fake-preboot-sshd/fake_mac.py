#!/usr/bin/env python3
"""A fake Mac for the fvunlock tests.

An SSH server that behaves like an Apple silicon Mac at the FileVault
pre-boot screen and after boot, plus a control HTTP API that switches
between the behaviours and counts the passwords received. The router code
under test is the real package, running in another container with the real
OpenSSH client and sshpass; this server is the only stand-in.

SSH on port 22. Control API on port 8080:

    POST /mode/<mode>   switch the behaviour
    GET  /stats         {"mode": <mode>, "passwords_received": {<mode>: N}}
    POST /reset         zero the counters

Modes (the advertised list is what the client reads out of its refusal):

    booted            keyboard-interactive; the password is accepted and
                      nothing else happens (a booted Mac with its drop-in)
    booted-unmarked   publickey,password,keyboard-interactive; the password
                      is accepted, no message (a booted Mac without it)
    preboot           the same list; the right password gets the unlock
                      message, the connection closes, the port stays closed
                      for FAKE_BOOT_SECONDS, then the mode is "booted"; a
                      wrong password is refused
    preboot-drop      the connection is reset right after the password
    preboot-hang      nothing is ever answered after the password
    unmarked          publickey,keyboard-interactive
    unknown-key       the pre-boot list, but presented with another host key
    closed            nothing listens on port 22

Environment: FAKE_PASSWORD (the one correct password; any user name is
accepted), FAKE_BOOT_SECONDS (default 2), FAKE_KEYS (directory holding the
host keys "host" and "other", default /keys).
"""

import json
import os
import socket
import struct
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import paramiko

PASSWORD = os.environ.get("FAKE_PASSWORD", "")
BOOT_SECONDS = float(os.environ.get("FAKE_BOOT_SECONDS", "2"))
KEYS_DIR = os.environ.get("FAKE_KEYS", "/keys")
HANG_SECONDS = 600

PREBOOT_LIST = "publickey,password,keyboard-interactive"
MARKED_LIST = "keyboard-interactive"
UNMARKED_LIST = "publickey,keyboard-interactive"
LISTS = {
    "booted": MARKED_LIST,
    "booted-unmarked": PREBOOT_LIST,
    "preboot": PREBOOT_LIST,
    "preboot-drop": PREBOOT_LIST,
    "preboot-hang": PREBOOT_LIST,
    "unmarked": UNMARKED_LIST,
    "unknown-key": PREBOOT_LIST,
    "closed": PREBOOT_LIST,
}
UNLOCK_TEXT = (
    "System successfully unlocked.\n"
    "You may now use SSH to authenticate normally."
)


def log(message):
    print("[fake] " + message, flush=True)


class State:
    """The current mode and the counters; every change happens under the lock."""

    def __init__(self):
        # A Condition: the control API waits on it until the SSH port
        # matches the mode it just set.
        self.lock = threading.Condition()
        self.mode = "booted"
        self.generation = 0
        self.booting = False
        self.passwords = {}
        self.port_open = False

    def set_mode(self, mode):
        with self.lock:
            self.mode = mode
            self.generation += 1
            self.booting = False

    def current_mode(self):
        with self.lock:
            return self.mode

    def advertised(self):
        with self.lock:
            return LISTS[self.mode]

    def listening(self):
        with self.lock:
            return self.mode != "closed" and not self.booting

    # Whether the SSH port is bound right now. The control API waits for
    # it before answering a mode switch, so "the mode is set" and "the
    # port is up" cannot come apart for a caller that connects at once.
    def set_port_open(self, value):
        with self.lock:
            self.port_open = value
            self.lock.notify_all()

    def wait_port_open(self, timeout=5):
        deadline = time.monotonic() + timeout
        with self.lock:
            while not self.port_open:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self.lock.wait(remaining)
            return True

    def wait_port_closed(self, timeout=5):
        deadline = time.monotonic() + timeout
        with self.lock:
            while self.port_open:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self.lock.wait(remaining)
            return True

    def count(self, password, user):
        """Count a received password under the mode it arrived in."""
        with self.lock:
            self.passwords[self.mode] = self.passwords.get(self.mode, 0) + 1
            number = self.passwords[self.mode]
            mode = self.mode
        log("password #%d in mode %s for %s (%s)" % (
            number, mode, user, "correct" if password == PASSWORD else "wrong"))
        return mode

    def start_boot(self):
        """After an unlock: close the port for a while, then be booted.
        A mode set in the meantime wins."""
        with self.lock:
            self.booting = True
            generation = self.generation
        time.sleep(BOOT_SECONDS)
        with self.lock:
            if generation == self.generation:
                self.booting = False
                self.mode = "booted"
                self.generation += 1
                log("booted")

    def stats(self):
        with self.lock:
            return {"mode": self.mode, "passwords_received": dict(sorted(self.passwords.items()))}

    def reset(self):
        with self.lock:
            self.passwords = {}


STATE = State()
HOST_KEY = paramiko.Ed25519Key.from_private_key_file(os.path.join(KEYS_DIR, "host"))
OTHER_KEY = paramiko.Ed25519Key.from_private_key_file(os.path.join(KEYS_DIR, "other"))


def drop(transport):
    """End the connection at once, with a reset rather than a close."""
    log("dropping the connection")
    sock = transport.sock
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        sock.close()  # with a zero linger this sends a reset, not a FIN
    except OSError:
        pass
    transport.close()


def password_outcome(password, user, transport):
    """What the Mac does once a password arrived, by mode."""
    mode = STATE.count(password, user)
    if password != PASSWORD:
        return paramiko.AUTH_FAILED
    if mode == "preboot":
        return UnlockQuery()
    if mode == "preboot-drop":
        drop(transport)
        return paramiko.AUTH_FAILED  # never delivered: the socket is gone
    if mode == "preboot-hang":
        time.sleep(HANG_SECONDS)
        return paramiko.AUTH_FAILED
    return paramiko.AUTH_SUCCESSFUL


class PasswordQuery(paramiko.server.InteractiveQuery):
    """The keyboard-interactive round that asks for the password."""

    def __init__(self):
        super().__init__("", "", ("Password: ", False))


class UnlockQuery(paramiko.server.InteractiveQuery):
    """The round after a right pre-boot password: PAM_TEXT_INFO arrives as
    the instruction of a request with no prompts."""

    def __init__(self):
        super().__init__("", UNLOCK_TEXT)


class FakeServer(paramiko.ServerInterface):
    """One connection's view of the Mac. keyboard-interactive is a dialogue
    in stages: the password prompt, then (at pre-boot) the unlock message,
    whose acknowledgement completes the unlock: the Mac pivots into macOS
    (the port goes away for a while) and tears the connection down."""

    def __init__(self, transport):
        self.transport = transport
        self.user = None
        self.stage = 0

    def get_allowed_auths(self, username):
        return STATE.advertised()

    def check_auth_none(self, username):
        # The probe: no method tried, just the list in the refusal.
        log("probe as %s" % username)
        return paramiko.AUTH_FAILED

    def check_auth_password(self, username, password):
        outcome = password_outcome(password, username, self.transport)
        if isinstance(outcome, paramiko.server.InteractiveQuery):
            return paramiko.AUTH_SUCCESSFUL  # no message over the password method
        return outcome

    def check_auth_interactive(self, username, submethods):
        self.user = username
        self.stage = 1
        return PasswordQuery()

    def check_auth_interactive_response(self, responses):
        if self.stage == 1:
            log("prompt answered for %s" % self.user)
            self.stage = 2
            outcome = password_outcome(
                responses[0] if responses else "", self.user, self.transport)
            if isinstance(outcome, paramiko.server.InteractiveQuery):
                self.stage = 3
            return outcome
        if self.stage == 3:
            log("unlock message acknowledged; booting")
            self.stage = 0
            threading.Thread(target=STATE.start_boot, daemon=True).start()
            threading.Timer(0.3, self.transport.close).start()
            return paramiko.AUTH_SUCCESSFUL
        return paramiko.AUTH_FAILED

    def check_channel_request(self, kind, chanid):
        return paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED


def handle(sock):
    """One SSH connection: the transport thread runs the callbacks."""
    key = OTHER_KEY if STATE.current_mode() == "unknown-key" else HOST_KEY
    transport = paramiko.Transport(sock)
    transport.add_server_key(key)
    try:
        transport.start_server(server=FakeServer(transport))
    except (paramiko.SSHException, EOFError, OSError) as error:
        log("handshake failed: %r" % (error,))
        transport.close()
        return
    transport.join()


def listen_loop():
    """Accept connections while the fake "listens"; closed mode and the
    boot pause after an unlock take the port away."""
    while True:
        if not STATE.listening():
            STATE.set_port_open(False)
            time.sleep(0.1)
            continue
        server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        server.bind(("0.0.0.0", 22))
        server.listen(8)
        STATE.set_port_open(True)
        server.settimeout(0.2)
        try:
            while STATE.listening():
                try:
                    sock, _ = server.accept()
                except socket.timeout:
                    continue
                threading.Thread(target=handle, args=(sock,), daemon=True).start()
        finally:
            server.close()
            STATE.set_port_open(False)


class Control(BaseHTTPRequestHandler):
    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/stats":
            self.reply(200, STATE.stats())
        else:
            self.reply(404, {"error": "unknown path"})

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        self.rfile.read(length)
        if self.path == "/reset":
            STATE.reset()
            self.reply(200, STATE.stats())
        elif self.path.startswith("/mode/"):
            mode = self.path[len("/mode/"):]
            if mode not in LISTS:
                self.reply(404, {"error": "unknown mode", "modes": sorted(LISTS)})
                return
            STATE.set_mode(mode)
            log("mode %s" % mode)
            # Answer only once the port matches the mode: into a listening
            # mode, the SSH socket must be there for whoever connects next;
            # into closed, it must be gone.
            if STATE.listening():
                STATE.wait_port_open()
            else:
                STATE.wait_port_closed()
            self.reply(200, {"mode": mode})
        else:
            self.reply(404, {"error": "unknown path"})

    def log_message(self, format, *args):
        pass


def main():
    threading.Thread(target=listen_loop, daemon=True).start()
    log("up, mode %s" % STATE.current_mode())
    ThreadingHTTPServer(("0.0.0.0", 8080), Control).serve_forever()


if __name__ == "__main__":
    main()
