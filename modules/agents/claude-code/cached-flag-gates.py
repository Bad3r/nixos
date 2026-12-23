# Copyright (c) 2026 Bad3r

"""Stop Claude Code refusing features only because telemetry is off.

With telemetry off Claude Code never downloads feature flags. Some gates then
refuse although the flag cached on disk is on, and one refuses on the telemetry
variables alone. Each patch skips that one requirement. A flag that is off still
refuses, and nothing here changes what Claude Code sends.

The functions that report where a flag came from stay stock: sandbox and Remote
Control protections use them to distrust a cached flag.

The binary holds ahead-of-time compiled x86-64 code and no JavaScript source, so
a gate is found by its instructions. Addresses are wildcards, because every
release moves them.

Usage: cached-flag-gates.py <binary> <output>
Writes <output> only when a gate changed.
Exit 0: every gate is patched. Exit 4: a gate was not found, the rest are patched.
"""

import re
import sys
from pathlib import Path

GATE_NOT_FOUND = 4

# Every pattern names the bytes to overwrite `site`, stock or patched, and gives
# their replacement.
GATES = {
    # flagOn("tengu_melodic_tide") && flag.source === "payload"
    "code-review eval run": (
        (
            rb"\x55\xe8.{4}\x85\xc0\x0f\x84.{4}"  # call flagOn; je refuse
            rb"(?P<site>\x49\x8b|\xeb\x59)\xb5.{4}\x48\x89\x34\x24\xe8.{4}"  # read the flag again
            rb".{58}\x49\xbapaylload\xe8.{4}\x75."  # source === "payload"; jne refuse
            rb"\x41\x8d\x46\x01\xeb."
        ),  # return true
        b"\xeb\x59",  # jmp to `return true`
    ),
    # checkGateCachedOrBlocking: if (!isEnabled()) return listed(flag) === true
    "saved flags in blocking gates": (
        (
            rb"\xe8.{4}\xe8.{4}(?P<site>[\x75\xeb]\x5d)"  # isEnabled(); jne read the flag
            rb"\x48\x85\xdb\x74.\x49\x85\x5d\x68\x75.\x8b\x43\x0c\x0d\x00\x00\x80\x00"
            rb"\x3d.{4}\x75.\x48\x63\xc0\x49\x8d\x8d.{4}\x48\x8d\x0c\x81\x8b\x09"
            rb"\x4d\x8b\xa5.{4}\x49\x01\xcc\x4c\x89\xfe\x48\x89\xdf\x41\xff\xd4"
            rb"\x48\x83\xf8\x07\x0f\x94\xc0"
        ),  # listed(flag) === true
        b"\xeb\x5d",  # jmp
    ),
    # if (!isGrowthBookEnabled()) refuse, ahead of the tengu_ccr_bridge gate
    "Remote Control": (
        (
            rb"\xe8.{4}\xe8.{4}(?P<site>\x0f\x85|\x90\xe9).{4}"  # enabled(); jne check the gate
            rb"\xe8.{4}\x48\x83\xf8\x02\x75\x05\xe8.{4}"  # the variable to blame
            rb"\x48\x83\xf8\x0a\x76.\x49\x39\x45\xf8\x74."
        ),
        b"\x90\xe9",  # nop; jmp
    ),
    # if (turnsTelemetryOff(env)) refuse
    "remote-control --only-plugins": (
        (
            rb"\x48\x8b\x7d(?P<env>.)\xe8.{4}\x48\x8b\x7d(?P=env)\xe8.{4}\x85\xc0"
            rb"(?P<site>[\x74\xeb]\x1c)\xbf.{4}\xe8.{4}"  # je go on; load the message
            rb"\x41\x8d\x76\x0a\xe8.{4}\x48\x8b\x75.\xe9"
        ),  # refuse
        b"\xeb\x1c",  # jmp
    ),
}


def patch(data: bytearray) -> tuple[list[str], list[str]]:
    """Patch the gates in place and return the names changed and not found."""
    changed, missing = [], []
    for name, (pattern, replacement) in GATES.items():
        sites = [m.start("site") for m in re.finditer(pattern, data, re.DOTALL)]
        if len(sites) != 1:
            print(
                f"cached-flag-gates: expected one {name!r} gate, found {len(sites)}; "
                "the compiled code changed",
                file=sys.stderr,
            )
            missing.append(name)
            continue
        site = slice(sites[0], sites[0] + len(replacement))
        if data[site] != replacement:
            data[site] = replacement
            changed.append(name)
    return changed, missing


def main() -> int:
    """Write the patched copy of argv[1] to argv[2]."""
    binary, output = map(Path, sys.argv[1:])
    data = bytearray(binary.read_bytes())
    changed, missing = patch(data)
    if changed:
        output.write_bytes(data)
        print(f"Claude Code gates patched: {', '.join(changed)}")
    return GATE_NOT_FOUND if missing else 0


if __name__ == "__main__":
    sys.exit(main())
