# Copyright (c) 2026 Bad3r
"""The way into the namespaces a sandbox's QEMU runs in."""

import os
from typing import TYPE_CHECKING

from sbx.errors import SbxError
from sbx.proc import capture

if TYPE_CHECKING:
    from collections.abc import Sequence

    from sbx.config import Tools
    from sbx.proc import Captured

PROBE_LIMIT = 4096
PROBE_TIMEOUT = 10
DENIED = b"Operation not permitted"


def _probe(prefix: Sequence[str], tools: Tools) -> Captured:
    # The C locale keeps the message DENIED matches.
    environment = {**os.environ, "LC_ALL": "C"}
    return capture([*prefix, tools.socat, "-V"], PROBE_LIMIT, PROBE_TIMEOUT, env=environment)


def entry(tools: Tools, pid: int) -> list[str]:
    """Return the command prefix that runs a program in the namespaces of QEMU `pid`.

    The kernel lets a caller join QEMU's user namespace only from the namespace
    that created it or an ancestor. A caller in a user namespace of its own, such
    as the bwrap of the Claude desktop app, gets EPERM, so the user manager, which
    also runs the session daemon, runs the program for it. Whoever reaches QEMU's
    pid here already drives that daemon, so this opens nothing new to the caller.
    """
    direct = [
        tools.nsenter,
        "--target",
        str(pid),
        "--user",
        "--net",
        "--preserve-credentials",
        "--",
    ]
    result = _probe(direct, tools)
    # Any other failure, such as a QEMU that exited, is the caller's to report.
    if result.code == 0 or DENIED not in result.stderr:
        return direct
    # --pipe hands over the caller's descriptors; the unit ends once they close.
    relayed = [
        tools.systemd_run,
        "--user",
        "--quiet",
        "--collect",
        "--wait",
        "--pipe",
        "--service-type=exec",
        "--description=sbx relay into a sandbox namespace",
        "--",
        *direct,
    ]
    result = _probe(relayed, tools)
    if result.code == 0:
        return relayed
    detail = result.stderr.decode(errors="replace").strip() or (
        "it timed out" if result.code is None else f"it exited {result.code}"
    )
    msg = (
        "this process runs in a user namespace that cannot enter the sandbox's, "
        f"and systemd-run --user failed too: {detail}"
    )
    raise SbxError(msg, code="namespace-denied")
