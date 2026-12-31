# Copyright (c) 2026 Bad3r
"""Show the notifications of WhatsAppGo that arrive as JSON lines on stdin.

desktop.sh sets PATH to the directory of notify-send. A session-bus connection
would also expose unrelated desktop services.
"""

import html
import json
import subprocess
import sys


def fields(line: str) -> tuple[str, str]:
    """Return the title and the body of one notification."""
    title, body = json.loads(line)
    if not isinstance(title, str) or not isinstance(body, str):
        msg = "unexpected notification"
        raise TypeError(msg)
    return title, body


for line in sys.stdin:
    try:
        title, body = fields(line)
        # The title is plain text. The body is markup, and notify-send decodes
        # its backslash escapes.
        subprocess.run(
            [
                "notify-send",
                "--app-name=WhatsAppGo",
                "--",
                title[:256],
                html.escape(body[:2048]).replace("\\", "\\\\"),
            ],
            check=True,
            timeout=5,
        )
    except (ValueError, TypeError, subprocess.SubprocessError) as error:
        print("WhatsAppGo notification failed:", type(error).__name__, file=sys.stderr)
