# Copyright (c) 2026 Bad3r
"""Answer systemd-resolved's lookup hook: blocked names do not exist.

usage: blocked-domains-dns.py <domains.json>

Speaks io.systemd.Resolve.Hook over the varlink socket systemd passes as fd 3.
An empty reply tells resolved to carry on with its normal lookup.
"""

import json
import socket
import sys
import threading
from pathlib import Path

NXDOMAIN = 3


def load_endings(path: str) -> tuple[str, ...]:
    """Turn domains into name endings; names are compared with a leading dot."""
    domains = json.loads(Path(path).read_text())
    return tuple(d[1:] if d.startswith("*") else f".{d}" for d in domains)


def reply(message: dict, endings: tuple[str, ...]) -> dict:
    """Refuse the question if it names a blocked domain."""
    if message.get("method") != "io.systemd.Resolve.Hook.ResolveRecord":
        # resolved then sends this hook every name, unfiltered.
        return {
            "error": "org.varlink.service.MethodNotFound",
            "parameters": {"method": message.get("method", "")},
        }
    for question in message["parameters"]["question"]:
        name = question["key"]["name"].lower().rstrip(".")
        if f".{name}".endswith(endings):
            print(f"refused {name}", flush=True)
            return {"parameters": {"rcode": NXDOMAIN}}
    return {"parameters": {}}


def serve(connection: socket.socket, endings: tuple[str, ...]) -> None:
    """Answer NUL-terminated messages until resolved closes the connection."""
    pending = b""
    with connection:
        while data := connection.recv(65536):
            *messages, pending = (pending + data).split(b"\0")
            for message in messages:
                answer = json.dumps(reply(json.loads(message), endings))
                connection.sendall(answer.encode() + b"\0")


def main() -> None:
    """Serve each connection in its own thread."""
    endings = load_endings(sys.argv[1])
    listener = socket.socket(fileno=3)
    while True:
        connection, _ = listener.accept()
        threading.Thread(target=serve, args=(connection, endings), daemon=True).start()


main()
