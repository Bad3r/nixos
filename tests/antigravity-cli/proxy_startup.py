# Copyright (c) 2026 Bad3r
"""Start the proxy like systemd does, and check what it wrote when it reports ready.

The working directory holds the start script as proxy-start, and gets the state
directory of the proxy as state/antigravity-proxy.
"""

import os
import socket
import subprocess
import sys
from pathlib import Path

sock_path = str(Path.cwd() / "notify.sock")
state_dir = Path.cwd() / "state/antigravity-proxy"
srv = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
srv.bind(sock_path)
srv.settimeout(20.0)
env = dict(os.environ, NOTIFY_SOCKET=sock_path, STATE_DIRECTORY=str(state_dir))
proc = subprocess.Popen(
    [Path.cwd() / "proxy-start"], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT
)
ready = False
try:
    msg, _ = srv.recvfrom(4096)
    assert msg == b"READY=1", f"unexpected notify payload: {msg!r}"
    # All artifacts must already exist at the moment READY=1 arrives.
    for rel in ("bundle.pem", "spki.txt", "ca/mitmproxy-ca-cert.pem", "drift"):
        assert (state_dir / rel).exists(), f"missing {rel} after READY=1"
    ready = True
finally:
    if proc.poll() is None:
        proc.terminate()
    out = proc.communicate(timeout=10)[0].decode("utf-8", "replace")
    srv.close()
    if not ready:
        sys.stderr.write(out)

# configure() logs each override with the proto field it selected.
flags_line = next((line for line in out.splitlines() if "proxy_overrides: flags=" in line), None)
assert flags_line, out
for want in (
    "'generic-system-prompt': {'boolValue': False}",
    "'enable-programmatic-tools': {'boolValue': True}",
    "'comma-flag': {'stringValue': 'a,b=c'}",
    "'numeric-string': {'stringValue': '42'}",
):
    assert want in flags_line, f"{want} missing from {flags_line}"
