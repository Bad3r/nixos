# Copyright (c) 2026 Bad3r
"""The command line: the JSON record, exit codes, and the work directory."""

import dataclasses
import fcntl
import io
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
import unittest.mock
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

from browser_fetch import browser, cli, fetch
from browser_fetch import cookies as jar

from tests.fakes import FakeBrowser, fake_curl

cli_browser = cli.camoucat

SECRET = "s3cr3t-session-value"  # noqa: S105 - a stand-in cookie value


class RecordTest(unittest.TestCase):
    """The JSON record's text window."""

    def test_window_counts_utf16(self) -> None:
        """Offset and length are UTF-16 code units, as the plugin counts them."""
        page = fetch.Page(
            "ok", "https://example.org/", 200, content_type="text/plain", text="a😀bc"
        )
        record = cli.record(page, 2, 2)
        self.assertEqual((record["length"], record["text"]), (5, "\ude00b"))
        self.assertEqual(json.loads(json.dumps(record))["text"], "\ude00b")

    def test_flags(self) -> None:
        """The record says whether the type is binary."""
        page = fetch.Page("ok", "https://example.org/", 200, content_type="application/pdf")
        record = cli.record(page, 0, None)
        self.assertTrue(record["binary"])
        self.assertNotIn("savedPath", record)

    def test_converted_document_is_not_binary(self) -> None:
        """A PDF a converter turned into text pages like text, so it gets the read-on note."""
        raw = fetch.Page("ok", "https://example.org/a.pdf", 200, content_type="application/pdf")
        converted = dataclasses.replace(raw, text="# Title", converted=True)
        self.assertTrue(cli.record(raw, 0, None)["binary"])
        self.assertFalse(cli.record(converted, 0, None)["binary"])


class MainTest(unittest.TestCase):
    """main() against a fake curl."""

    def setUp(self) -> None:
        """Point the work directory at a fresh runtime dir and install the fake curl."""
        self.fake, self.holder = fake_curl()
        self.runtime = Path(tempfile.mkdtemp(prefix="browser-fetch-runtime-"))
        env = unittest.mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": str(self.runtime)})
        env.start()
        self.addCleanup(env.stop)
        curl_patch = unittest.mock.patch.object(cli.tools, "CURL", self.fake.path)
        curl_patch.start()
        self.addCleanup(curl_patch.stop)
        cookie = jar.Cookie("session", SECRET, "example.org", "/", 2**62, secure=True, created=1)
        self.browser = FakeBrowser(own=[cookie])
        browser_patch = unittest.mock.patch.object(cli, "camoucat", return_value=self.browser)
        browser_patch.start()
        self.addCleanup(browser_patch.stop)

    def tearDown(self) -> None:
        """Remove the fakes."""
        self.holder.cleanup()
        __import__("shutil").rmtree(self.runtime)

    def run_main(self, *argv: str) -> tuple[int, str, str]:
        """Run main and return its status, stdout and stderr."""
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            status = cli.main(list(argv))
        return status, out.getvalue(), err.getvalue()

    def test_success_leaves_no_work_directory(self) -> None:
        """A fetch prints the record and removes its work directory."""
        self.fake.serve(
            {
                "https://example.org/": {
                    "status": 200,
                    "headers": {"Content-Type": "text/plain"},
                    "body": "hi",
                }
            }
        )
        status, out, _ = self.run_main("--json", "https://example.org/")
        self.assertEqual(status, 0)
        self.assertEqual(json.loads(out)["text"], "hi")
        self.assertEqual(list(self.runtime.iterdir()), [])

    def test_a_binary_body_is_saved_where_save_dir_says(self) -> None:
        """--save-dir names the directory, made private with its parents; the cache is untouched."""
        url = "https://example.org/font"
        self.fake.serve(
            {url: {"status": 200, "headers": {"Content-Type": "font/woff2"}, "body": "FONT"}}
        )
        cache = self.runtime / "cache"
        target = self.runtime / "session" / "tool-results"
        with unittest.mock.patch.dict(os.environ, {"XDG_CACHE_HOME": str(cache)}):
            status, out, _ = self.run_main("--json", "--save-dir", str(target), "--", url)
            self.assertEqual(status, 0)
            (saved,) = target.iterdir()
            self.assertEqual(json.loads(out)["savedPath"], str(saved))
            self.assertEqual((saved.suffix, saved.read_bytes()), (".woff2", b"FONT"))
            self.assertEqual(saved.stat().st_mode & 0o777, 0o600)
            self.assertEqual(target.stat().st_mode & 0o777, 0o700)
            self.assertFalse(cache.exists())
            self.run_main("--json", url)
            self.assertEqual(len(list((cache / "browser-fetch").iterdir())), 1)

    def test_text_output_takes_the_window(self) -> None:
        """Without --json, --offset and --max-chars still choose the code units printed."""
        self.fake.serve(
            {
                "https://example.org/": {
                    "status": 200,
                    "headers": {"Content-Type": "text/plain"},
                    "body": "a😀bcdef",
                }
            }
        )
        status, out, _ = self.run_main("--offset", "3", "--max-chars", "2", "https://example.org/")
        self.assertEqual((status, out), (0, "bc\n"))
        status, out, _ = self.run_main("--offset", "2", "--max-chars", "2", "https://example.org/")
        self.assertEqual((status, out), (0, "?b\n"))

    def test_raw_prints_the_source(self) -> None:
        """--raw prints an HTML page's source; without it the page is Markdown."""
        url = "https://example.org/"
        body = "<h1>Hi</h1><p>" + "words " * 40 + "</p>"
        headers = {"Content-Type": "text/html"}
        self.fake.serve({url: {"status": 200, "headers": headers, "body": body}})
        self.assertEqual(self.run_main("--raw", url)[:2], (0, f"{body}\n"))
        status, out, _ = self.run_main("--json", url)
        self.assertEqual(status, 0)
        self.assertIn("# Hi", json.loads(out)["text"])
        self.assertNotIn("finalUrl", json.loads(out))

    def test_lines_number_the_page_and_its_links(self) -> None:
        """--lines numbers lines and links, and the record's table holds each link's URL."""
        url = "https://example.org/old"
        final = "https://example.org/docs/page"
        body = '<h1>Hi</h1><p>See <a href="next">Next</a>, <a href="https://b.org/x">B</a>.</p>'
        self.fake.serve(
            {
                url: {"status": 302, "headers": {"Location": final}},
                final: {"status": 200, "headers": {"Content-Type": "text/html"}, "body": body},
            }
        )
        text = "L0: # Hi\nL1: \nL2: See \u30100\u2020Next\u3011, \u30101\u2020B\u2020b.org\u3011."
        self.assertEqual(self.run_main("--lines", url)[:2], (0, f"{text}\n"))
        _, out, _ = self.run_main("--lines", "--json", "--offset", "4", "--max-chars", "4", url)
        page = json.loads(out)
        self.assertEqual((page["text"], page["length"]), ("# Hi", len(text)))
        self.assertEqual(page["links"], ["https://example.org/docs/next", "https://b.org/x"])

    def test_lines_of_a_rendered_page_and_of_plain_text(self) -> None:
        """--lines numbers the browser's DOM, and text without links has an empty table."""
        url = "https://example.org/"
        self.browser.rendered = browser.Rendered(url, 200, "text/html", '<a href="/js">JS</a>')
        _, out, _ = self.run_main("--lines", "--json", "--browser", "always", url)
        page = json.loads(out)
        self.assertEqual(page["text"], "L0: \u30100\u2020JS\u3011")
        self.assertEqual(page["links"], ["https://example.org/js"])
        self.fake.serve(
            {url: {"status": 200, "headers": {"Content-Type": "text/plain"}, "body": "one\ntwo\n"}}
        )
        page = json.loads(self.run_main("--lines", "--json", url)[1])
        self.assertEqual((page["text"], page["links"]), ("L0: one\nL1: two", []))

    def test_raw_keeps_an_http_error_off_stdout(self) -> None:
        """With --raw or --lines, a failed page is an error, so stdout holds only a page."""
        url = "https://example.org/"
        self.fake.serve({url: {"status": 404}})
        for form in ("--raw", "--lines"):
            with self.subTest(form=form):
                status, out, err = self.run_main(form, url)
                self.assertEqual((status, out), (cli.FETCH_EXIT, ""))
                self.assertIn(f"{url} answered HTTP 404 Not Found", err)

    def test_final_url_names_only_a_redirects_end(self) -> None:
        """Another spelling of the URL is no redirect; an HTTP error after one is."""
        self.fake.serve(
            {
                "https://example.org": {"status": 200, "headers": {"Content-Type": "text/plain"}},
                "https://example.org/": {"status": 200, "headers": {"Content-Type": "text/plain"}},
                "https://example.org/old": {"status": 301, "headers": {"Location": "/new"}},
                "https://example.org/new": {"status": 404},
                "https://example.org/a%2Fb": {"status": 301, "headers": {"Location": "/a/b"}},
                "https://example.org/a/b": {"status": 404},
                "https://example.org/a%2Fb/c": {"status": 301, "headers": {"Location": "/a/b%2Fc"}},
                "https://example.org/a/b%2Fc": {"status": 404},
                "https://example.org/?q=a%26b": {"status": 301, "headers": {"Location": "/?q=a&b"}},
                "https://example.org/?q=a&b": {"status": 404},
            }
        )
        for spelled in (
            "https://Example.org",
            "https://example.org/x/%2e%2e",
            r"https://example.org\.",
        ):
            _, out, _ = self.run_main("--json", spelled)
            self.assertNotIn("finalUrl", json.loads(out))
        _, out, _ = self.run_main("--json", "https://example.org/old")
        self.assertEqual(json.loads(out)["finalUrl"], "https://example.org/new")
        for escaped, plain in (("a%2Fb", "a/b"), ("a%2Fb/c", "a/b%2Fc"), ("?q=a%26b", "?q=a&b")):
            _, out, _ = self.run_main("--json", f"https://example.org/{escaped}")
            self.assertEqual(json.loads(out)["finalUrl"], f"https://example.org/{plain}")

    def test_firefoxs_escaped_apostrophe_is_no_redirect(self) -> None:
        """Firefox writes an apostrophe in a query as %27, which is the URL asked for."""
        url = "https://example.org/?q=it's"
        rendered = url.replace("'", "%27")
        self.browser.rendered = browser.Rendered(rendered, 200, "text/html", "<p>hi</p>")
        _, out, _ = self.run_main("--json", "--browser", "always", url)
        self.assertEqual(json.loads(out)["via"], "browser")
        self.assertNotIn("finalUrl", json.loads(out))

    def test_raw_failure_still_prints_the_warnings(self) -> None:
        """A page that failed under --raw keeps the warnings of its fetch."""
        page = fetch.Page("http_error", "https://example.org/", 404, warnings=["not saved"])
        page.notes = ["no fingerprint"]
        with (
            unittest.mock.patch.object(fetch, "fetch", return_value=page),
            unittest.mock.patch.dict(os.environ, {"BROWSER_FETCH_DEBUG": "1"}),
        ):
            status, out, err = self.run_main("--raw", page.url)
        self.assertEqual((status, out), (cli.FETCH_EXIT, ""))
        self.assertIn("warning: not saved", err)
        self.assertIn("note: no fingerprint", err)

    def test_failure_leaves_no_work_directory_and_no_cookie(self) -> None:
        """A failed fetch exits 4, masks the cookie and removes its work directory."""
        self.fake.serve(
            {"https://example.org/": {"status": 0, "exit": 99, "stderr": f"cookie {SECRET}\n"}}
        )
        status, out, err = self.run_main("--json", "https://example.org/")
        self.assertEqual((status, out), (cli.FETCH_EXIT, ""))
        self.assertTrue(err.startswith("browser-fetch: "))
        self.assertNotIn(SECRET, err)
        self.assertEqual(list(self.runtime.iterdir()), [])

    def test_unwritable_state_still_fetches_with_curl(self) -> None:
        """With no usable browser state, a page curl can fetch is still fetched, in both modes."""
        self.fake.serve(
            {"https://example.org/": {"status": 200, "headers": {"Content-Type": "text/plain"}}}
        )
        state = self.runtime.parent / f"{self.runtime.name}-state"
        state.mkdir(mode=0o500)
        self.addCleanup(state.rmdir)
        self.addCleanup(state.chmod, 0o700)
        with (
            unittest.mock.patch.object(cli, "camoucat", cli_browser),
            unittest.mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(state)}),
        ):
            for mode in ("never", "auto"):
                with self.subTest(mode=mode):
                    status, out, _ = self.run_main(
                        "--json", "--browser", mode, "https://example.org/"
                    )
                    self.assertEqual((status, json.loads(out)["via"]), (0, "curl"))

    def test_owner_file_is_locked_before_it_is_named(self) -> None:
        """A sweep can never find a run's owner file unlocked."""
        workdir = self.runtime / f"{cli.WORK_PREFIX}race"
        workdir.mkdir()
        named_at_lock: list[bool] = []
        flock = fcntl.flock

        def watch(fd: int, operation: int) -> None:
            named_at_lock.append((workdir / cli.OWNER).exists())
            flock(fd, operation)

        with unittest.mock.patch.object(cli.fcntl, "flock", watch):
            os.close(cli.claim(workdir))
        self.assertEqual(named_at_lock, [False])
        self.assertTrue((workdir / cli.OWNER).exists())

    def test_screenshot_renders_and_saves_the_image(self) -> None:
        """--screenshot always renders, saves the PNG as binary bodies are and prints its path."""
        url = "https://example.org/"
        saved = self.runtime / "cache" / "browser-fetch"

        def camoucat(_workdir: Path, screenshot: str | None, **_options: bool) -> FakeBrowser:
            image = b"PNG " + str(screenshot).encode()
            self.browser.rendered = dataclasses.replace(answer, screenshot=image)
            return self.browser

        answer = browser.Rendered(url, 200, "text/html", "<p>hi</p>")
        environ = {"XDG_CACHE_HOME": str(saved.parent)}
        with (
            unittest.mock.patch.object(cli, "camoucat", camoucat),
            unittest.mock.patch.dict(os.environ, environ),
        ):
            status, out, _ = self.run_main("--screenshot", url)
            (image,) = saved.iterdir()
            self.assertEqual((status, out), (0, f"{image}\n"))
            self.assertEqual((image.suffix, image.read_bytes()), (".png", b"PNG window"))
            self.assertEqual(image.stat().st_mode & 0o777, 0o600)
            self.assertEqual(self.fake.calls(), [])
            _, out, _ = self.run_main("--json", "--full-page", "--screenshot", url)
            self.assertEqual(Path(json.loads(out)["screenshot"]).read_bytes(), b"PNG full")
            answer = browser.Rendered(url, 404, "text/html", "<p>no</p>")
            status, out, _ = self.run_main("--screenshot", url)
            self.assertEqual((status, out), (0, f"{url} answered HTTP 404 Not Found\n"))
            self.assertEqual(len(list(saved.iterdir())), 2)

    def test_a_missing_screenshot_is_a_failure(self) -> None:
        """No image exits 5 after the reason; the JSON record keeps the page and the warning."""
        url = "https://example.org/"
        self.browser.rendered = browser.Rendered(
            url, 200, "text/html", "<p>hi</p>", warnings=("no screenshot was taken: refused",)
        )

        def camoucat(_workdir: Path, _screenshot: str | None, **_options: bool) -> FakeBrowser:
            return self.browser

        with unittest.mock.patch.object(cli, "camoucat", camoucat):
            status, out, err = self.run_main("--screenshot", url)
            self.assertEqual((status, out), (cli.BROWSER_EXIT, ""))
            self.assertIn("no screenshot was taken: refused", err)
            status, out, _ = self.run_main("--json", "--screenshot", url)
        self.assertEqual((status, json.loads(out)["text"]), (0, "hi"))
        self.assertEqual(json.loads(out)["warnings"], ["no screenshot was taken: refused"])

    def test_an_unsaved_screenshot_is_a_failure(self) -> None:
        """An image that cannot be saved exits 5 and says why, with the fetch's other warnings."""
        url = "https://example.org/"
        self.browser.rendered = browser.Rendered(
            url, 200, "text/html", "<p>hi</p>", screenshot=b"PNG", warnings=("not closed",)
        )

        def camoucat(_workdir: Path, _screenshot: str | None, **_options: bool) -> FakeBrowser:
            return self.browser

        full = OSError(28, "No space left on device")
        with (
            unittest.mock.patch.object(cli, "camoucat", camoucat),
            unittest.mock.patch.object(fetch, "_save_binary", side_effect=full),
        ):
            status, out, err = self.run_main("--screenshot", url)
        self.assertEqual((status, out), (cli.BROWSER_EXIT, ""))
        self.assertIn("not closed", err)
        self.assertIn("No space left on device", err)

    def test_screenshot_options_that_contradict(self) -> None:
        """A full page without a screenshot, or a screenshot without the browser, is refused."""
        for given in (["--full-page"], ["--screenshot", "--browser", "never"]):
            with self.subTest(given=given), self.assertRaises(SystemExit):
                self.run_main(*given, "https://example.org/")

    def test_invalid_deadline_is_refused(self) -> None:
        """Non-positive, non-finite and non-numeric --deadline values exit with usage status."""
        for bad in ("0", "-0", "-1", "-0.5", "nan", "NaN", "inf", "-inf", "abc"):
            with self.subTest(deadline=bad), self.assertRaises(SystemExit) as raised:
                self.run_main("--deadline", bad, "https://example.org/")
            self.assertEqual(raised.exception.code, cli.USAGE_EXIT)
        self.assertEqual(self.fake.calls(), [])
        self.assertEqual(
            cli._arguments(["--deadline", "0.5", "https://example.org/"]).deadline,  # noqa: SLF001  # pyright: ignore[reportPrivateUsage]
            0.5,
        )

    def test_invalid_url(self) -> None:
        """An invalid URL exits 2 before any request."""
        status, _, err = self.run_main("ftp://example.org/")
        self.assertEqual((status, err), (cli.USAGE_EXIT, "browser-fetch: Invalid URL\n"))
        self.assertEqual(self.fake.calls(), [])

    def test_a_dotless_loopback_host_is_fetched(self) -> None:
        """Localhost is requested like any host, over the URL's own http."""
        html = {"Content-Type": "text/html"}
        self.fake.serve(
            {"http://localhost:8080/": {"status": 200, "headers": html, "body": "<p>up</p>"}}
        )
        status, out, _ = self.run_main("http://localhost:8080/")
        self.assertEqual(status, 0)
        self.assertIn("up", out)
        self.assertEqual(self.fake.calls()[0]["argv"][-1], "http://localhost:8080/")

    def test_unexpected_error_is_one_line_without_secrets(self) -> None:
        """Any other exception exits 7 with its type alone: no traceback, no message."""
        with unittest.mock.patch.object(
            fetch, "fetch", side_effect=RuntimeError(f"cookie {SECRET}")
        ):
            status, out, err = self.run_main("https://example.org/")
        self.assertEqual((status, out), (cli.INTERNAL_EXIT, ""))
        self.assertEqual(err, "browser-fetch: unexpected RuntimeError\n")

    def test_cookie_warnings_are_in_the_record_and_on_stderr(self) -> None:
        """Cookies a busy profile kept out are reported, and the page still comes back."""
        self.browser.store_error = cli.browser.BrowserError("busy")
        self.fake.serve(
            {
                "https://example.org/": {
                    "status": 200,
                    "headers": {"Content-Type": "text/plain", "Set-Cookie": "a=1; Max-Age=60"},
                    "body": "hi",
                }
            }
        )
        status, out, err = self.run_main("--json", "https://example.org/")
        warning = "1 cookie changes were not saved: busy"
        self.assertEqual((status, json.loads(out)["warnings"]), (0, [warning]))
        self.assertEqual(err, f"browser-fetch: warning: {warning}\n")

    def test_warnings_come_before_the_error(self) -> None:
        """A failed fetch's warnings are printed first, so the last line is the error."""
        self.browser.store_error = cli.browser.BrowserError("busy")
        self.fake.serve(
            {
                "https://example.org/": {
                    "status": 302,
                    "headers": {"Location": "/next", "Set-Cookie": "a=1; Max-Age=60"},
                }
            }
        )
        status, _, err = self.run_main("https://example.org/")
        lines = err.splitlines()
        self.assertEqual(status, cli.FETCH_EXIT)
        self.assertEqual(lines[0], "browser-fetch: warning: 1 cookie changes were not saved: busy")
        self.assertTrue(lines[-1].startswith("browser-fetch: request to https://example.org/next"))

    def test_unusable_jar_exits_3(self) -> None:
        """A cookie database that cannot be used safely exits 3 with the reason."""
        self.browser.jar_error = jar.CookieError("schema version 18")
        status, out, err = self.run_main("https://example.org/")
        self.assertEqual(
            (status, out, err), (cli.COOKIE_EXIT, "", "browser-fetch: schema version 18\n")
        )

    def test_no_cookies_reads_and_writes_nothing(self) -> None:
        """--no-cookies leaves the jar alone, both ways."""
        self.fake.serve(
            {
                "https://example.org/": {
                    "status": 200,
                    "headers": {"Content-Type": "text/plain", "Set-Cookie": "a=1; Max-Age=60"},
                }
            }
        )
        status, _, _ = self.run_main("--no-cookies", "https://example.org/")
        self.assertEqual((status, self.browser.reads, self.browser.stored), (0, 0, []))
        self.assertNotIn("Cookie:", self.fake.calls()[0]["config"])


class SweepTest(unittest.TestCase):
    """Work directories left by a killed run, and those of live runs."""

    def setUp(self) -> None:
        """A runtime directory to sweep."""
        self.runtime = Path(tempfile.mkdtemp(prefix="browser-fetch-runtime-"))
        self.addCleanup(lambda: __import__("shutil").rmtree(self.runtime, ignore_errors=True))

    def workdir(self, name: str, *, owner: bool = True) -> Path:
        """A work directory, with an owner file unless told otherwise."""
        path = self.runtime / f"{cli.WORK_PREFIX}{name}"
        path.mkdir()
        if owner:
            (path / cli.OWNER).touch()
        return path

    def test_unlocked_owner_is_gone(self) -> None:
        """No lock on the owner file means the run died: its directory goes."""
        self.workdir("1-dead")
        cli.sweep(self.runtime)
        self.assertEqual(list(self.runtime.iterdir()), [])

    def test_locked_owner_is_alive_whatever_its_pid(self) -> None:
        """A held lock keeps the directory, even under a PID no process here has."""
        live = self.workdir("999999999-other-namespace")
        fd = os.open(live / cli.OWNER, os.O_RDWR)
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            cli.sweep(self.runtime)
            self.assertEqual(list(self.runtime.iterdir()), [live])
        finally:
            os.close(fd)

    def test_vanishing_entry_is_not_an_error(self) -> None:
        """A directory removed between the listing and its inspection is skipped."""
        self.workdir("1-racing")
        real_stat = Path.stat

        def vanish(path: Path, **kwargs: object) -> os.stat_result:
            if path.name.endswith("racing"):
                raise FileNotFoundError(path)
            return real_stat(path, **kwargs)  # type: ignore[arg-type]

        with unittest.mock.patch.object(Path, "stat", vanish):
            cli.sweep(self.runtime)

    def test_ownerless_directory_waits_for_its_owner(self) -> None:
        """A directory without an owner file is kept until it is old."""
        young = self.workdir("1-young", owner=False)
        old = self.workdir("2-old", owner=False)
        stale = time.time() - cli.ORPHAN_SECONDS - 10
        os.utime(old, (stale, stale))
        cli.sweep(self.runtime)
        self.assertEqual(list(self.runtime.iterdir()), [young])


class SignalTest(unittest.TestCase):
    """SIGTERM mid-fetch still removes the work directory."""

    def test_sigterm(self) -> None:
        """A terminated run exits 143 and leaves nothing behind."""
        with tempfile.TemporaryDirectory(prefix="browser-fetch-runtime-") as runtime:
            script = (
                "import sys, time, unittest.mock\n"
                "from browser_fetch import cli, fetch\n"
                "def slow(url, settings):\n"
                "    print('started', flush=True)\n"
                "    time.sleep(30)\n"
                "with unittest.mock.patch.object(fetch, 'fetch', slow):\n"
                "    sys.exit(cli.main(['https://example.org/']))\n"
            )
            child = subprocess.Popen(
                [
                    sys.executable,
                    "-I",
                    "-c",
                    f"import sys; sys.path.insert(0, {str(Path.cwd())!r})\n{script}",
                ],
                env={**os.environ, "XDG_RUNTIME_DIR": runtime},
                stdout=subprocess.PIPE,
                text=True,
            )
            if child.stdout is None:
                self.fail("no pipe to the child")
            self.assertEqual(child.stdout.readline().strip(), "started")
            self.assertEqual(len(list(Path(runtime).iterdir())), 1)
            child.send_signal(signal.SIGTERM)
            self.assertEqual(child.wait(timeout=10), 128 + signal.SIGTERM)
            child.stdout.close()
            self.assertEqual(list(Path(runtime).iterdir()), [])
