# Copyright (c) 2026 Bad3r
"""mitmproxy addon that answers some requests itself and passes the rest on.

_request-filter.nix puts answers.json beside it: pairs of a status and the paths that get it.
"""

import json
import os
import posixpath
import re
import socket
from pathlib import Path
from urllib.parse import unquote

from mitmproxy import http

ANSWERS = [
    (re.compile(pattern, re.IGNORECASE), status)
    for status, patterns in json.loads(Path(__file__).with_name("answers.json").read_text())
    for pattern in patterns
]


def answer(flow: http.HTTPFlow) -> int | None:
    """Return the status for this path, or None when the request passes."""
    path = flow.request.path.split("?", 1)[0]
    while (decoded := unquote(path)) != path:
        path = decoded
    path = posixpath.normpath("/" + path.replace("\\", "/").lstrip("/"))
    return next((status for pattern, status in ANSWERS if pattern.search(path)), None)


def running() -> None:
    """Tell systemd that the proxy is ready."""
    # Called only once the port is bound, so `systemctl start` fails when another program holds it.
    address = os.environ.get("NOTIFY_SOCKET")
    if address is None:  # CI runs the proxy without systemd
        return
    if address.startswith("@"):
        address = "\0" + address[1:]
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as notify:
        notify.sendto(b"READY=1", address)


def requestheaders(flow: http.HTTPFlow) -> None:
    """Stream the body of a request that passes."""
    if answer(flow) is None:
        flow.request.stream = True


def request(flow: http.HTTPFlow) -> None:
    """Answer a filtered request with an empty JSON object."""
    status = answer(flow)
    if status is not None:
        flow.response = http.Response.make(status, b"{}", {"content-type": "application/json"})


def responseheaders(flow: http.HTTPFlow) -> None:
    """Stream every response."""
    flow.response.stream = True
