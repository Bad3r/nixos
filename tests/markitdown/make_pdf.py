# Copyright (c) 2026 Bad3r
"""Write a one-page PDF with one line of text: make_pdf.py OUT."""

import sys
from pathlib import Path

stream = b"BT /F1 12 Tf 72 720 Td (MarkItDown PDF check) Tj ET\n"
objects = [
    b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
    b"2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n",
    (
        b"3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
        b"/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>\nendobj\n"
    ),
    b"4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
    (
        f"5 0 obj\n<< /Length {len(stream)} >>\nstream\n".encode("ascii")
        + stream
        + b"endstream\nendobj\n"
    ),
]
parts = [b"%PDF-1.4\n"]
offsets = []
pos = len(parts[0])
for obj in objects:
    offsets.append(pos)
    parts.append(obj)
    pos += len(obj)
xref_pos = pos
xref = [f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode("ascii")]
xref.extend(f"{offset:010d} 00000 n \n".encode("ascii") for offset in offsets)
trailer = (
    f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n"
).encode("ascii")
Path(sys.argv[1]).write_bytes(b"".join([*parts, *xref, trailer]))
