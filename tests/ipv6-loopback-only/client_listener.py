# Copyright (c) 2026 Bad3r
"""Count the IPv6 connections that reach the client in /run/client-v6-conns."""

import contextlib
import socket
from pathlib import Path

log = Path("/run/client-v6-conns")
log.write_text("0\n")
with socket.socket(socket.AF_INET6, socket.SOCK_STREAM) as srv:
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    srv.bind(("fd00:db8::1", 18081))
    srv.listen(4)
    srv.settimeout(10.0)
    with contextlib.suppress(TimeoutError):
        conn, _ = srv.accept()
        log.write_text("1\n")
        conn.close()
