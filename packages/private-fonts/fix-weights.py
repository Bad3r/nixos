# Copyright (c) 2026 Bad3r
"""Set the weight class of the named fonts below the current folder.

Their other tables stay as they are.
"""

# fontTools has no types.
# pyright: basic

import io
import json
import pathlib
import struct
import sys

from fontTools.ttLib.sfnt import SFNTReader, SFNTWriter

weights = json.loads(sys.argv[1])
folder = pathlib.Path.cwd()
for path in sorted(folder.rglob("*")):
    weight = weights.pop(str(path.relative_to(folder)), None)
    if weight is None:
        continue
    with io.BytesIO(path.read_bytes()) as source, io.BytesIO() as output:
        reader = SFNTReader(source)
        writer = SFNTWriter(output, len(reader.tables), sfntVersion=reader.sfntVersion)
        # Preserve other tables as raw bytes rather than recompiling them.
        for tag in reader.keys():  # noqa: SIM118 - SFNTReader is not iterable
            data = reader[tag]
            if tag == "OS/2":
                data = data[:4] + struct.pack(">H", weight) + data[6:]
            writer[tag] = data
        writer.close()
        path.write_bytes(output.getvalue())
if weights:
    sys.exit(f"no such font: {', '.join(weights)}")
