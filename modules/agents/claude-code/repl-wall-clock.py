# Copyright (c) 2026 Bad3r

"""Rewrite how long a Code Mode script may compute without a pause.

Claude Code stops a REPL script whose own code runs this long between two tool
calls or timers. The limit is a constant with no setting: the `timeout` input
of the REPL tool does not raise it.

The binary holds ahead-of-time compiled x86-64 code and no JavaScript source, so
the constant is found by the instructions that initialize it next to the largest
`timeout` the tool accepts:

    maxTimeoutMs = 600000, wallClockMs = 30000

The first value is loaded from a constant pool, the second is an immediate.
Addresses are wildcards, because every release moves them.

Usage: repl-wall-clock.py <binary> <output> <ms>
Writes <output> only when the constant changed.
"""

import re
import struct
import sys
from pathlib import Path

STOCK_MS = 30_000
MAX_TIMEOUT_MS = 600_000
# JavaScriptCore tags a 32-bit integer in the upper half of its 64-bit value.
INT32_TAG = 0xFFFE << 48

INITIALIZERS = re.compile(
    rb"\x48\x8b\x05(?P<pool>.{4})"  # mov rax, [rip + pool]
    rb"\x49\x89\x85.{4}"  # mov [r13 + maxTimeoutMs], rax
    rb"\x49\xc7\x85.{4}(?P<ms>.{4})"  # mov qword [r13 + wallClockMs], ms
    rb"\x48\x8b\x05.{4}\x49\x89\x85",  # the next variable's initializer
    re.DOTALL,
)


def segments(data: bytes) -> list[tuple[int, int, int]]:
    """Return the file offset, address and file size of each loaded segment."""
    (table,) = struct.unpack_from("<Q", data, 32)
    size, count = struct.unpack_from("<HH", data, 54)
    headers = (struct.unpack_from("<IIQQQQ", data, table + size * i) for i in range(count))
    return [
        (offset, address, length) for kind, _, offset, address, _, length in headers if kind == 1
    ]


def pool_value(data: bytes, loaded: list[tuple[int, int, int]], match: re.Match) -> int | None:
    """Return the constant that the match's first instruction loads."""
    end = match.end("pool")
    (relative,) = struct.unpack("<i", match["pool"])
    for offset, address, length in loaded:
        if offset <= end < offset + length:
            target = address + end - offset + relative
            break
    else:
        return None
    for offset, address, length in loaded:
        if address <= target <= address + length - 8:
            return struct.unpack_from("<Q", data, offset + target - address)[0]
    return None


def main() -> int:
    """Write the patched copy of argv[1] to argv[2]."""
    binary, output = map(Path, sys.argv[1:3])
    wanted = int(sys.argv[3])
    data = bytearray(binary.read_bytes())
    if data[:6] != b"\x7fELF\x02\x01":
        sys.exit(f"repl-wall-clock: {binary} is not a 64-bit ELF binary")

    loaded = segments(data)
    sites = [
        match.start("ms")
        for match in INITIALIZERS.finditer(data)
        if struct.unpack("<i", match["ms"])[0] in (STOCK_MS, wanted)
        and pool_value(data, loaded, match) == INT32_TAG | MAX_TIMEOUT_MS
    ]
    if len(sites) != 1:
        sys.exit(
            f"repl-wall-clock: expected one wall clock constant, found {len(sites)}; "
            "the compiled code changed"
        )

    (current,) = struct.unpack_from("<i", data, sites[0])
    if current != wanted:
        struct.pack_into("<i", data, sites[0], wanted)
        output.write_bytes(data)
        print(f"Claude Code REPL wall clock: {current} -> {wanted} ms")
    return 0


if __name__ == "__main__":
    sys.exit(main())
