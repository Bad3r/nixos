# Copyright (c) 2026 Bad3r
"""Stand in for the Gemini API: answer every prompt with "stub reply".

Writes its port to the file port and logs each request to the file requests, both in
the working directory.
"""

import http.server
import json
from pathlib import Path

REQUESTS = Path("requests")
PORT = Path("port")
REPLY = {
    "candidates": [
        {
            "content": {"role": "model", "parts": [{"text": "stub reply"}]},
            "finishReason": "STOP",
        }
    ],
}


class Handler(http.server.BaseHTTPRequestHandler):
    """Log each request and send the reply as one event."""

    def do_POST(self) -> None:
        """Handle one prompt."""
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        with REQUESTS.open("a") as log:
            log.write(json.dumps({"path": self.path, "body": body}) + "\n")
        reply = f"data: {json.dumps(REPLY)}\r\n\r\n".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
PORT.with_suffix(".tmp").write_text(str(server.server_port))
PORT.with_suffix(".tmp").rename(PORT)
server.serve_forever()
