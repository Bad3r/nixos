# Copyright (c) 2026 Bad3r

"""Let Claude Code gates that demand a live flag download accept a cached flag.

A few gates read a feature flag and then also require that its value came from
a download made by the same process. With telemetry off Claude Code never
downloads flags, so these gates refuse even when the cached flag is on. Each
patch below skips the second requirement and keeps the first: a flag that is off
still refuses. Nothing here changes what Claude Code sends.

The binary holds ahead-of-time compiled x86-64 code and no JavaScript source, so
a gate is found by its instructions. Addresses are wildcards, because every
release moves them.

Usage: cached-flag-gates.py <binary> <output>
Exit 0: patched copy written. Exit 3: already patched, nothing written.
"""

import re
import sys
from pathlib import Path

ALREADY_PATCHED = 3

# Every pattern names the two bytes to overwrite `site` and the jump target `on`.
GATES = {
    # flagOn("tengu_melodic_tide") && flag.source === "payload"
    "code-review eval run": re.compile(
        rb"\x55\xe8.{4}\x85\xc0\x0f\x84.{4}"  # call flagOn; je refuse
        rb"(?P<site>\x49\x8b|\xeb.)\xb5.{4}\x48\x89\x34\x24\xe8.{4}"  # read the flag again
        rb".{0,60}?\x49\xbapaylload\xe8.{4}\x75."  # source === "payload"; jne refuse
        rb"(?P<on>\x41\x8d\x46\x01\xeb.)",  # return true
        re.DOTALL,
    ),
}


def patch(data: bytearray) -> bool:
    """Patch every gate in place and report whether anything changed."""
    changed = False
    for name, pattern in GATES.items():
        matches = list(pattern.finditer(data))
        if len(matches) != 1:
            sys.exit(
                f"cached-flag-gates: expected one {name!r} gate, found {len(matches)}; "
                "the compiled code changed"
            )
        site = matches[0].start("site")
        jump = bytes([0xEB, matches[0].start("on") - site - 2])  # jmp on
        if data[site : site + 2] != jump:
            data[site : site + 2] = jump
            changed = True
    return changed


def main() -> int:
    """Write the patched copy of argv[1] to argv[2]."""
    binary, output = map(Path, sys.argv[1:])
    data = bytearray(binary.read_bytes())
    if not patch(data):
        return ALREADY_PATCHED
    output.write_bytes(data)
    print(f"cached flags accepted by: {', '.join(GATES)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
