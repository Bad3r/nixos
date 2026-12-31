# A session-bus connection would also expose unrelated desktop services.
import html
import json
import subprocess
import sys

notify_send = sys.argv[1]

for line in sys.stdin:
    try:
        title, body = json.loads(line)
        if not isinstance(title, str) or not isinstance(body, str):
            raise ValueError("unexpected notification")
        # The title is plain text. The body is markup, and notify-send decodes
        # its backslash escapes.
        subprocess.run(
            [
                notify_send,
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
