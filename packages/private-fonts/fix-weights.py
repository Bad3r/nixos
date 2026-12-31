# Copyright (c) 2026 Bad3r
"""Set the weight class of the named fonts and keep their other tables as they are."""

# fontTools has no types.
# pyright: basic

import io
import json
import pathlib
import struct
import sys

from fontTools.ttLib.sfnt import SFNTReader, SFNTWriter

for name, weight in json.loads(sys.argv[1]).items():
    path = pathlib.Path(sys.argv[2]) / name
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
