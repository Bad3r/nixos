# Copyright (c) 2026 Bad3r
"""Answer on IPv4 and IPv6, and count the IPv6 connections in /run/peer-v6-conns."""

import socket
import threading
from pathlib import Path

PORT = 18080


def listen(family: socket.AddressFamily, address: str) -> socket.socket:
    """Return a listening socket. An IPv6 one takes no IPv4 connections."""
    sock = socket.socket(family, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    if family == socket.AF_INET6:
        sock.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    sock.bind((address, PORT))
    sock.listen(16)
    return sock


def serve_v4(sock: socket.socket) -> None:
    """Greet each connection."""
    while True:
        conn, _ = sock.accept()
        conn.sendall(b"ok-v4\n")
        conn.close()


def serve_v6(sock: socket.socket, log: Path) -> None:
    """Count and greet each connection."""
    count = 0
    while True:
        conn, _ = sock.accept()
        count += 1
        log.write_text(f"{count}\n")
        conn.sendall(b"ok-v6\n")
        conn.close()


v6_log = Path("/run/peer-v6-conns")
v6_log.write_text("0\n")
# Bind both sockets before starting threads so a tentative-address bind error
# exits the process and triggers systemd Restart=on-failure.
s4 = listen(socket.AF_INET, "0.0.0.0")  # noqa: S104 -- the client connects to the VLAN address.
s6 = listen(socket.AF_INET6, "fd00:db8::2")
threads = [
    threading.Thread(target=serve_v4, args=(s4,), daemon=True),
    threading.Thread(target=serve_v6, args=(s6, v6_log), daemon=True),
]
for thread in threads:
    thread.start()
for thread in threads:
    thread.join()
