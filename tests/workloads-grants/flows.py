# Copyright (c) 2026 Bad3r
"""Pass traffic between two addresses: flows.py ROLE HOST PORT.

Clients and the UDP sink print one line per round trip or received datagram, so
a stalled flow stops its log. The streams and the UDP pinger send nothing while
a file named pause exists in the working directory.
"""

import socket
import socketserver
import sys
import threading
import time
from contextlib import suppress
from pathlib import Path

PAUSE = Path("pause")
role, host, port = sys.argv[1], sys.argv[2], int(sys.argv[3])


class Echo(socketserver.StreamRequestHandler):
    """Send each line back."""

    def handle(self) -> None:
        """Serve one connection until its end."""
        for line in self.rfile:
            self.wfile.write(line)


def log(text: str) -> None:
    """Print a line at once."""
    print(text, flush=True)


def send(stream: socket.socket) -> None:
    """Keep sending lines that nobody asked for, until the connection is cut."""
    with suppress(OSError):
        while True:
            if not PAUSE.exists():
                stream.sendall(b"x\n")
            time.sleep(0.2)


if role == "echo-server":
    socketserver.ThreadingTCPServer.allow_reuse_address = True
    socketserver.ThreadingTCPServer((host, port), Echo).serve_forever()
elif role in ("stream-server", "stream-client"):
    # Either end sends unprompted and logs what it reads.
    if role == "stream-server":
        stream, _ = socket.create_server((host, port)).accept()
    else:
        stream = socket.create_connection((host, port), timeout=2)
        stream.settimeout(None)
    threading.Thread(target=send, args=(stream,), daemon=True).start()
    # The test cuts these connections, also during a switch, which fails if a
    # unit fails meanwhile. So a cut is a normal end.
    with suppress(OSError):
        for _ in stream.makefile("rb"):
            log("ok")
elif role == "echo-client":
    lines = socket.create_connection((host, port), timeout=2).makefile("rwb")
    while True:
        lines.write(b"x\n")
        lines.flush()
        if (answer := lines.readline()) != b"x\n":
            sys.exit(f"unexpected answer: {answer!r}")
        log("ok")
        time.sleep(0.2)
else:
    udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    if role == "udp-echo-server":
        udp.bind((host, port))
        while True:
            data, peer = udp.recvfrom(64)
            udp.sendto(data, peer)
    elif role == "push-server":
        udp.bind((host, port))
        _, peer = udp.recvfrom(64)
        while True:
            udp.sendto(b"p", peer)
            time.sleep(0.2)
    elif role == "push-client":
        udp.sendto(b"hi", (host, port))
        while True:
            udp.recv(64)
            log("ok")
    elif role == "udp-sink":
        udp.bind((host, port))
        while True:
            udp.recv(64)
            log("leak")
    elif role == "udp-pinger":
        # Keeps sending whether or not echoes come back.
        udp.settimeout(0.5)
        while True:
            if PAUSE.exists():
                time.sleep(0.2)
                continue
            udp.sendto(b"x", (host, port))
            try:
                udp.recv(64)
                log("ok")
            except TimeoutError:
                pass
            time.sleep(0.2)
    else:
        sys.exit(f"unknown role: {role}")
