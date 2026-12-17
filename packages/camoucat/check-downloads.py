# Copyright (c) 2026 Bad3r
"""Check that Playwright's own download options reach disk through the browser's Juggler."""

import argparse
import http.server
import tempfile
import threading
import time
from pathlib import Path

from playwright.sync_api import sync_playwright

BODY = b"camoucat download check\n"
# Seconds a context close may take while /slow is still streaming.
CLOSE_LIMIT = 10
PAGE = b'<a id="file" href="/file">file</a><a id="slow" href="/slow">slow</a>'


class Server(http.server.BaseHTTPRequestHandler):
    """An attachment, one that never finishes, and pages linking both."""

    def log_message(self, format: str, *args: object) -> None:  # noqa: A002
        """Keep the build log to the check's own lines."""

    def do_GET(self) -> None:
        """Serve the page or one of its attachments."""
        if self.path in {"/", "/coop"}:
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            if self.path == "/coop":
                # Firefox swaps the top-level browsing context for this page.
                self.send_header("Cross-Origin-Opener-Policy", "same-origin")
            self.send_header("Content-Length", str(len(PAGE)))
            self.end_headers()
            self.wfile.write(PAGE)
            return
        if self.path not in {"/file", "/slow"}:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        filename = "file.bin" if self.path == "/file" else "slow.bin"
        self.send_header("Content-Disposition", f'attachment; filename="{filename}"')
        if self.path == "/file":
            self.send_header("Content-Length", str(len(BODY)))
            self.end_headers()
            self.wfile.write(BODY)
            return
        self.send_header("Content-Length", str(1 << 30))
        self.end_headers()
        try:
            for _ in range(600):
                self.wfile.write(b"0" * 1024)
                time.sleep(0.05)
        except OSError:
            pass


def require(condition: bool, message: str) -> None:  # noqa: FBT001
    """Fail with the observed contract violation."""
    if not condition:
        raise RuntimeError(message)


def main() -> None:
    """Save, refuse and cancel a download with the options this Playwright sends."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    args = parser.parse_args()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    origin = f"http://127.0.0.1:{server.server_address[1]}/"
    with (
        tempfile.TemporaryDirectory(prefix="camoucat-downloads-") as home,
        sync_playwright() as playwright,
    ):
        # A download that misses Playwright's folder fails here instead of landing in it.
        Path(home, "Downloads").write_bytes(b"")
        browser = playwright.firefox.launch(
            executable_path=args.executable, headless=True, env={"HOME": home}
        )
        try:
            accepting = browser.new_context(accept_downloads=True)
            page = accepting.new_page()
            page.goto(origin)
            with page.expect_download() as saved:
                page.click("#file")
            require(saved.value.failure() is None, f"The download failed: {saved.value.failure()}")
            require(
                Path(saved.value.path()).read_bytes() == BODY,
                "The saved file differs from the response",
            )
            require(saved.value.suggested_filename == "file.bin", "The download lost its file name")
            with page.expect_download() as slow:
                page.click("#slow")
            slow.value.cancel()
            require(
                slow.value.failure() == "canceled",
                f"A canceled download reports {slow.value.failure()!r}",
            )
            page.goto(f"{origin}coop")
            with page.expect_download(timeout=30000) as swapped:
                page.click("#file")
            require(
                Path(swapped.value.path()).read_bytes() == BODY,
                "A download after a browsing context swap differs from the response",
            )
            # The server holds /slow open for 30 s, which a close that waits on it would show.
            with page.expect_download():
                page.click("#slow")
            started = time.monotonic()
            accepting.close()
            require(
                time.monotonic() - started < CLOSE_LIMIT,
                "Closing a context waited on its in-flight download",
            )

            refusing = browser.new_context(accept_downloads=False)
            page = refusing.new_page()
            page.goto(origin)
            with page.expect_download() as refused:
                page.click("#file")
            require(
                refused.value.failure() is not None, "A context that refuses downloads saved one"
            )
            refusing.close()
        finally:
            browser.close()
            server.shutdown()
    print(
        "PASS: a download saves, cancels, survives a browsing context swap, ends with its"
        " context and is refused under Playwright's download options"
    )


if __name__ == "__main__":
    main()
