# Copyright (c) 2026 Bad3r
"""Pages fetched through browser-fetch: redirects, limits, PDFs and failures."""

import contextlib
import datetime as dt
import http.server
import os
import tempfile
import threading
import time
import unittest
import unittest.mock
from pathlib import Path
from typing import override

from browser_fetch import browser, convert, tools
from kagi_search import fetch, render, webrun


class AddressTest(unittest.TestCase):
    """Which URLs the fetcher refuses."""

    def test_refused_urls(self) -> None:
        """User information, other schemes, and malformed URLs are never requested."""
        urls = [
            "http://user:pw@example.com/",
            "https://example.com@10.0.0.1/",
            "file:///etc/passwd",
            "ftp://example.com/",
            "http://exa mple.com/",
            "http://example.com\\@evil.example/",
            "http://[::1/",
            "http://example.com:99999/",
            "http://256.1.1.1/",
            "http://-1.0.0.1/",
        ]
        with unittest.mock.patch.object(fetch.browser_fetch, "fetch") as request:
            for url in urls:
                with self.subTest(url=url), self.assertRaises(fetch.InvalidURLError):
                    fetch.fetch_page(url)
            request.assert_not_called()

    def test_a_backslash_in_the_query_is_encoded(self) -> None:
        """Only one before the query can change the host or the path."""
        self.assertEqual(
            fetch.normalize_url("https://example.com/a?p=b\\c#d\\e"),
            "https://example.com/a?p=b%5Cc#d%5Ce",
        )

    def test_a_host_is_named_as_browser_fetch_names_it(self) -> None:
        """A second reading of the name could reach another site."""
        for url, expected in {
            "https://fa\u00df.example/": "https://xn--fa-hia.example/",
            "https://B\u00fccher.example:8443/a": "https://xn--bcher-kva.example:8443/a",
            "https://i\u2764.ws/": "https://xn--i-7iq.ws/",
            "http://0x7f.1/": "http://127.0.0.1/",
            "http://[0:0::1]:80/": "http://[::1]:80/",
        }.items():
            with self.subTest(url=url):
                self.assertEqual(fetch.normalize_url(url), expected)


TRICKLE_BYTES = 80
TRICKLE_STEP = 0.05
# Longer than the URLs that browser-fetch itself accepts.
LONG_PATH = "a" * 3000
PDF_BODY = b"%PDF-1.4\n" + b"x" * 200_000
MARKER = "the marker"
LONG_TEXT = b"x\n" * 65_536 + MARKER.encode()
MISSING_BYTES = 100
TEST_DEADLINE_SECONDS = 1
DEADLINE_SLACK_SECONDS = 1


class _Handler(http.server.BaseHTTPRequestHandler):
    """Serve a page and redirects, recording request headers."""

    seen: list[tuple[str, str | None, str | None]] = []  # noqa: RUF012 - shared by test design

    def do_GET(self) -> None:  # noqa: PLR0911 - one answer per path
        """Answer /page with HTML and /fine, /hop, or /ftp with a redirect."""
        type(self).seen.append(
            (self.path, self.headers.get("Cookie"), self.headers.get("User-Agent"))
        )
        host = self.headers.get("Host", "")
        targets = {
            "/hop": f"http://localhost:{host.rsplit(':', 1)[-1]}/page",
            "/ftp": "ftp://example.test/x",
            "/fine": "/page",
            "/space": "/my page",
            "/accent": "/caf\u00e9".encode().decode("latin-1"),
            "/a%2Fb": "/a/b",
            "/hop-space": f"http://localhost:{host.rsplit(':', 1)[-1]}/my page",
            "/hop-long": f"http://localhost:{host.rsplit(':', 1)[-1]}/{LONG_PATH}",
        }
        if self.path == "/trickle":
            self.trickle()
            return
        if self.path in targets:
            self.send_response(302)
            self.send_header("Location", targets[self.path])
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if self.path == "/challenge":
            self.send_response(403)
            self.send_header("cf-mitigated", "challenge")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if self.path == "/gone":
            self.send_error(404)
            return
        if self.path == "/doc.pdf":
            self.send_response(200)
            self.send_header("Content-Type", "application/pdf")
            self.end_headers()
            self.wfile.write(PDF_BODY)
            return
        if self.path in {"/short.pdf", "/short.txt"}:
            self.send_response(200)
            kind = "application/pdf" if self.path.endswith(".pdf") else "text/plain"
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(PDF_BODY) + MISSING_BYTES))
            self.end_headers()
            self.wfile.write(PDF_BODY)
            return
        if self.path in {"/long.txt", "/long-chunked.txt"}:
            self.long(chunked=self.path == "/long-chunked.txt")
            return
        body = b"<title>Local</title><p>hello</p>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def long(self, *, chunked: bool) -> None:
        """Send LONG_TEXT with its length declared or as chunks."""
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        if chunked:
            self.send_header("Transfer-Encoding", "chunked")
        else:
            self.send_header("Content-Length", str(len(LONG_TEXT)))
        self.end_headers()
        body = b"%x\r\n%b\r\n0\r\n\r\n" % (len(LONG_TEXT), LONG_TEXT) if chunked else LONG_TEXT
        # The fetcher hangs up once the body is past its limit.
        with contextlib.suppress(ConnectionError):
            self.wfile.write(body)

    def trickle(self) -> None:
        """Send TRICKLE_BYTES of body one byte per TRICKLE_STEP seconds."""
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(TRICKLE_BYTES))
        self.end_headers()
        try:
            for _ in range(TRICKLE_BYTES):
                self.wfile.write(b"x")
                self.wfile.flush()
                time.sleep(TRICKLE_STEP)
        except OSError:
            return

    @override
    def log_message(self, format: str, *args: object) -> None:
        """Keep the test output quiet."""


def _require_curl() -> None:
    """Skip the calling test class where browser-fetch's curl is not a store path yet."""
    if tools.CURL.startswith("@"):
        msg = "the source tree's curl is not a store path; run against the installed package"
        raise unittest.SkipTest(msg)


class FetchTest(unittest.TestCase):
    """The fetcher, with browser-fetch's own curl, against a server on 127.0.0.1."""

    @override
    @classmethod
    def setUpClass(cls) -> None:
        _require_curl()

    @override
    def setUp(self) -> None:
        _Handler.seen = []
        state = tempfile.TemporaryDirectory()
        self.addCleanup(state.cleanup)
        self.runtime = Path(state.name) / "run"
        self.runtime.mkdir()
        environment = unittest.mock.patch.dict(
            os.environ,
            {
                "XDG_STATE_HOME": f"{state.name}/state",
                "XDG_CACHE_HOME": f"{state.name}/cache",
                "XDG_RUNTIME_DIR": str(self.runtime),
                "no_proxy": "*",
            },
        )
        environment.start()
        self.addCleanup(environment.stop)
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.base = f"http://127.0.0.1:{server.server_address[1]}"

    def test_a_loopback_page_is_opened_by_address_and_by_localhost(self) -> None:
        """http://127.0.0.1:<port>/ and http://localhost:<port>/ both return the page."""
        for base in (self.base, self.base.replace("127.0.0.1", "localhost")):
            with self.subTest(base=base):
                page = fetch.fetch_page(f"{base}/")
                self.assertEqual((page.url, page.content_type), (f"{base}/", "text/html"))
                self.assertFalse(page.redirected)
                self.assertEqual(render.render(page).lines, ["hello"])
        self.assertEqual([path for path, _, _ in _Handler.seen], ["/", "/"])
        self.assertTrue(all("Firefox/" in (agent or "") for _, _, agent in _Handler.seen))
        self.assertEqual(list(self.runtime.iterdir()), [])

    def test_redirects_are_followed_to_any_host(self) -> None:
        """A redirect on the same host and one to another host both end on the page."""
        other = self.base.replace("127.0.0.1", "localhost")
        for path, final in (
            ("/fine", f"{self.base}/page"),
            ("/hop", f"{other}/page"),
            ("/space", f"{self.base}/my%20page"),
            ("/accent", f"{self.base}/caf%C3%A9"),
            ("/a%2Fb", f"{self.base}/a/b"),
            ("/hop-space", f"{other}/my%20page"),
            ("/hop-long", f"{other}/{LONG_PATH}"),
        ):
            with self.subTest(path=path):
                page = fetch.fetch_page(self.base + path)
                self.assertEqual((page.url, page.redirected), (final, True))
                self.assertEqual(render.render(page).lines, ["hello"])

    def test_a_fragment_is_not_a_redirect(self) -> None:
        """A URL with a fragment that answers directly is not a redirect."""
        self.assertFalse(fetch.fetch_page(f"{self.base}/page#part").redirected)

    def test_redirect_to_another_scheme_is_refused(self) -> None:
        """A redirect to ftp is refused."""
        with self.assertRaises(fetch.InvalidURLError):
            fetch.fetch_page(f"{self.base}/ftp")

    def test_redirects_between_hosts_end(self) -> None:
        """A chain of redirects to other hosts stops at the limit."""
        with (
            unittest.mock.patch.object(fetch, "MAX_REDIRECTS", 0),
            self.assertRaisesRegex(fetch.FetchError, "more than 0 redirects"),
        ):
            fetch.fetch_page(f"{self.base}/hop")

    def test_an_http_error_is_a_failure(self) -> None:
        """browser-fetch's http_error outcome is no page."""
        with self.assertRaisesRegex(fetch.FetchError, r"^HTTP 404 Not Found$"):
            fetch.fetch_page(f"{self.base}/gone")

    def test_a_challenged_page_comes_from_the_browser(self) -> None:
        """A bot challenge hands the page to the browser, whose DOM and warnings come back."""
        rendered = browser.Rendered(
            f"{self.base}/challenge", 200, "text/html", "<p>rendered</p>", warnings=("not saved",)
        )
        with (
            unittest.mock.patch.object(browser.Camoucat, "identity", return_value=None),
            unittest.mock.patch.object(browser.Camoucat, "render", return_value=rendered),
        ):
            page = fetch.fetch_page(f"{self.base}/challenge")
        self.assertEqual(render.render(page).lines, ["rendered"])
        self.assertEqual(page.warnings, ("not saved",))

    def test_a_browser_pdf_past_the_size_limit_is_refused(self) -> None:
        """The limit holds for a PDF that the browser received; the error keeps the warnings."""
        rendered = browser.Rendered(
            f"{self.base}/challenge",
            200,
            fetch.PDF_TYPE,
            body=PDF_BODY,
            warnings=("not saved",),
        )
        with (
            unittest.mock.patch.object(browser.Camoucat, "identity", return_value=None),
            unittest.mock.patch.object(browser.Camoucat, "render", return_value=rendered),
        ):
            page = fetch.fetch_page(f"{self.base}/challenge")
            self.assertEqual(page.data, PDF_BODY)
            with (
                unittest.mock.patch.object(fetch, "MAX_PDF_BYTES", len(PDF_BODY) - 1),
                self.assertRaisesRegex(fetch.FetchError, r"larger than .*; not saved$"),
            ):
                fetch.fetch_page(f"{self.base}/challenge")

    def test_a_browser_that_fails_fails_the_page(self) -> None:
        """A challenge the browser could not answer is a FetchError with the browser's reason."""
        broken = browser.BrowserError("no display")
        with (
            unittest.mock.patch.object(browser.Camoucat, "identity", side_effect=broken),
            self.assertRaisesRegex(fetch.FetchError, "no display"),
        ):
            fetch.fetch_page(f"{self.base}/challenge")

    def test_a_trickling_page_stops_at_the_deadline(self) -> None:
        """A server sending a byte at a time cannot hold the fetch past its deadline."""
        started = time.monotonic()
        with self.assertRaisesRegex(fetch.FetchError, "timed out"):
            fetch.fetch_page(f"{self.base}/trickle", started + TEST_DEADLINE_SECONDS)
        elapsed = time.monotonic() - started
        self.assertLess(elapsed, TEST_DEADLINE_SECONDS + DEADLINE_SLACK_SECONDS)

    def test_a_pdf_keeps_its_bytes(self) -> None:
        """A PDF up to the size limit comes back whole, as bytes and without text."""
        with unittest.mock.patch.object(fetch, "MAX_PDF_BYTES", len(PDF_BODY)):
            page = fetch.fetch_page(f"{self.base}/doc.pdf")
        self.assertEqual((page.content_type, page.body), (fetch.PDF_TYPE, None))
        self.assertEqual(page.data, PDF_BODY)

    def test_a_pdf_past_the_size_limit_is_refused(self) -> None:
        """A PDF one byte past the limit fails instead of coming back cut off."""
        with (
            unittest.mock.patch.object(fetch, "MAX_PDF_BYTES", len(PDF_BODY) - 1),
            self.assertRaisesRegex(fetch.FetchError, "larger than"),
        ):
            fetch.fetch_page(f"{self.base}/doc.pdf")

    def test_the_page_limit_cuts_only_longer_pages(self) -> None:
        """A page past the limit comes back up to it, marked as cut; one at the limit is whole."""
        for path in ("/long.txt", "/long-chunked.txt"):
            for limit, cut in ((len(LONG_TEXT), False), (len(LONG_TEXT) - 1, True)):
                with (
                    self.subTest(path=path, limit=limit),
                    unittest.mock.patch.object(fetch, "MAX_PAGE_BYTES", limit),
                ):
                    page = fetch.fetch_page(self.base + path)
                    self.assertEqual(page.cut, cut)
                    self.assertEqual(page.body, LONG_TEXT[:limit].decode())

    def test_find_says_when_it_did_not_see_the_whole_page(self) -> None:
        """A find for text past the limit names the gap; on the whole page it matches."""
        url = f"{self.base}/long.txt"
        limit = len(LONG_TEXT) - len(MARKER)
        missing = f'No matching text found for "{MARKER}" in the part that was read'
        for size, expected in ((limit, missing), (2 * limit, MARKER)):
            with (
                self.subTest(size=size),
                unittest.mock.patch.object(fetch, "MAX_PAGE_BYTES", size),
                tempfile.TemporaryDirectory() as state,
            ):
                response = webrun.handle(
                    {"id": "s", "commands": {"find": [{"ref_id": url, "pattern": MARKER}]}},
                    search=unittest.mock.Mock(),
                    fetch=fetch.fetch_page,
                    render=unittest.mock.Mock(),
                    convert=unittest.mock.Mock(),
                    images=False,
                    directory=Path(state) / "kagi" / "web-run",
                    now=lambda: dt.datetime.now(dt.UTC),
                    log=lambda _: None,
                )
                output = str(response["output"])
                self.assertIn(expected, output.split("\n", 2)[2])
                self.assertEqual("Page cut off" in output, size == limit)

    def test_a_body_cut_short_is_refused(self) -> None:
        """A PDF or page that ends before its declared length fails."""
        for path in ("/short.pdf", "/short.txt"):
            with self.subTest(path=path), self.assertRaises(fetch.FetchError):
                fetch.fetch_page(self.base + path)


class TextTest(unittest.TestCase):
    """What becomes of a body's text."""

    def test_a_cut_inside_a_character_drops_it(self) -> None:
        """A cut page ends at its last whole character."""
        response = fetch.browser_fetch.Page("ok", "https://x.org/", 200, content_type="text/plain")
        response.text = "ab\u3042"
        with (
            unittest.mock.patch.object(fetch.browser_fetch, "fetch", return_value=response),
            unittest.mock.patch.object(fetch, "MAX_PAGE_BYTES", 4),
        ):
            page = fetch.fetch_page("https://x.org/")
        self.assertEqual((page.body, page.cut), ("ab", True))

    def test_half_a_surrogate_pair_becomes_a_question_mark(self) -> None:
        """A title that a script cut inside an emoji still gives text that is valid Unicode."""
        self.assertEqual(fetch.cut_text("a\ud83d b \U0001f600"), ("a? b \U0001f600", False))

    def test_an_unreadable_pdf_is_a_fetch_error(self) -> None:
        """A conversion that fails is the page's failure, with its reason."""
        broken = convert.ConversionError("the converter died")
        with (
            unittest.mock.patch.object(convert, "document_to_markdown", side_effect=broken),
            self.assertRaisesRegex(fetch.FetchError, "could not be read: the converter died"),
        ):
            fetch.pdf_text(b"%PDF", time.monotonic() + 1)
