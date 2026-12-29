# Copyright (c) 2026 Bad3r
"""The session's redirect guard policy and the browser's environment."""

import base64
import errno
import json
import os
import re
import socket
import subprocess
import tempfile
import time
import unittest
import unittest.mock
import urllib.request
from pathlib import Path
from typing import TYPE_CHECKING, Any

from browser_fetch import session, tools
from playwright.sync_api import Error as PlaywrightError

from tests.namespaces import require_namespaces, run_in_namespace

if TYPE_CHECKING:
    from collections.abc import Callable

TARGET = "https://a.example/start"


class PolicyTest(unittest.TestCase):
    """Top-level document requests, held to WebFetch's redirect policy before they are sent."""

    def policy(self) -> session.Policy:
        """A policy for a fetch of TARGET."""
        return session.Policy(target=TARGET, token="t")  # noqa: S106 - a test token

    def test_target_and_same_host_redirects_go(self) -> None:
        """The fetch's own URL and a same-host redirect, and that redirect's request, go out."""
        policy = self.policy()
        self.assertTrue(policy.check("navigate", "", TARGET, 0))
        self.assertTrue(policy.check("redirect", TARGET, "https://www.a.example/next", 302))
        self.assertTrue(policy.check("navigate", "", "https://www.a.example/next", 0))
        self.assertIsNone(policy.blocked)

    def test_redirect_to_another_host_is_stopped_and_kept(self) -> None:
        """The first refused hop is recorded with its status; nothing goes out after it."""
        policy = self.policy()
        self.assertFalse(policy.check("redirect", TARGET, "https://login.b.example/", 302))
        self.assertEqual(
            policy.blocked,
            {"origin": TARGET, "target": "https://login.b.example/", "status": 302},
        )
        self.assertFalse(policy.check("navigate", "", TARGET, 0))

    def test_hop_that_redirects_back_is_never_sent(self) -> None:
        """An off-host hop is refused before it is requested, whatever follows it."""
        policy = self.policy()
        self.assertFalse(policy.check("redirect", TARGET, "https://track.b.example/?r=back", 301))
        self.assertFalse(policy.check("navigate", "", "https://track.b.example/?r=back", 0))

    def test_script_navigation(self) -> None:
        """A page's own navigation follows the policy from the page it leaves."""
        policy = self.policy()
        self.assertTrue(policy.check("navigate", TARGET, "https://a.example/other", 0))
        self.assertFalse(policy.check("navigate", TARGET, "http://a.example/plain", 0))
        self.assertEqual(policy.blocked and policy.blocked["target"], "http://a.example/plain")

    def test_https_to_http_downgrade_back_to_approved_url_is_refused(self) -> None:
        """A script on an upgraded https page cannot navigate back to an approved http URL."""
        plain = "http://a.example/start"
        hop = "http://a.example/hop1"
        secure = "https://a.example/secure"
        for back in (plain, hop):
            with self.subTest(back=back):
                policy = session.Policy(target=plain, token="t")  # noqa: S106
                self.assertTrue(policy.check("navigate", "", plain, 0))
                self.assertTrue(policy.check("redirect", plain, hop, 302))
                self.assertTrue(policy.check("redirect", hop, secure, 301))
                self.assertFalse(policy.check("navigate", secure, back, 0))
                self.assertEqual(policy.blocked, {"origin": secure, "target": back, "status": 0})

    def test_about_blank_origin_only_starts_approved_urls(self) -> None:
        """An about: origin behaves as a navigation with no page origin."""
        for origin in ("about:blank", "about:srcdoc"):
            with self.subTest(origin=origin):
                policy = self.policy()
                self.assertTrue(policy.check("navigate", origin, TARGET, 0))
                self.assertFalse(policy.check("navigate", origin, "https://a.example/elsewhere", 0))
                self.assertEqual(
                    policy.blocked,
                    {"origin": TARGET, "target": "https://a.example/elsewhere", "status": 0},
                )

    def test_history_back_downgrade_after_upgrade_is_refused(self) -> None:
        """An upgraded policy refuses unattributed navigations back to http URLs."""
        plain = "http://a.example/start"
        hop = "http://a.example/hop1"
        secure = "https://a.example/secure"
        secure2 = "https://a.example/next"
        policy = session.Policy(target=plain, token="t")  # noqa: S106
        self.assertTrue(policy.check("navigate", "", plain, 0))
        self.assertTrue(policy.check("redirect", plain, hop, 302))
        self.assertTrue(policy.check("redirect", hop, secure, 301))
        self.assertTrue(policy.check("navigate", secure, secure2, 0))
        self.assertTrue(policy.check("navigate", "", secure, 0))
        for origin, back in (("", plain), ("", hop), ("about:blank", plain)):
            with self.subTest(origin=origin, back=back):
                upgraded = session.Policy(target=plain, token="t")  # noqa: S106
                self.assertTrue(upgraded.check("navigate", "", plain, 0))
                self.assertTrue(upgraded.check("redirect", plain, hop, 302))
                self.assertTrue(upgraded.check("redirect", hop, secure, 301))
                self.assertFalse(upgraded.check("navigate", origin, back, 0))
                self.assertEqual(upgraded.blocked, {"origin": secure, "target": back, "status": 0})

    def test_post_upgrade_http_from_pre_upgrade_origin_is_refused(self) -> None:
        """After an upgrade, a pre-upgrade http origin cannot load or redirect to http."""
        plain = "http://a.example/start"
        hop = "http://a.example/hop1"
        secure = "https://a.example/secure"
        for kind, status in (("navigate", 0), ("redirect", 302)):
            for origin in (plain, hop):
                for back in (plain, hop):
                    with self.subTest(kind=kind, origin=origin, back=back):
                        upgraded = session.Policy(target=plain, token="t")  # noqa: S106
                        self.assertTrue(upgraded.check("navigate", "", plain, 0))
                        self.assertTrue(upgraded.check("redirect", plain, hop, 302))
                        self.assertTrue(upgraded.check("redirect", hop, secure, 301))
                        self.assertFalse(upgraded.check(kind, origin, back, status))
                        self.assertNotIn(back, upgraded.approved)
                        self.assertEqual(
                            upgraded.blocked, {"origin": origin, "target": back, "status": status}
                        )

    def test_unrequested_browser_navigation_is_refused(self) -> None:
        """A browser-initiated load of anything but the target is refused."""
        self.assertFalse(self.policy().check("navigate", "", "https://a.example/elsewhere", 0))

    def test_server_needs_the_token(self) -> None:
        """Only the guard addon, holding the token, gets an answer other than refusal."""
        policy = self.policy()
        server = session.policy_server(policy)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        url = f"http://127.0.0.1:{server.server_port}/check"
        body = json.dumps({"kind": "navigate", "from": "", "to": TARGET, "status": 0}).encode()
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

        def ask(token: str) -> bool:
            request = urllib.request.Request(url, data=body, headers={"X-Token": token})
            with opener.open(request, timeout=5) as reply:
                return bool(json.loads(reply.read())["allow"])

        self.assertFalse(ask("wrong"))
        self.assertTrue(ask("t"))


class CanonicalTargetTest(unittest.TestCase):
    """The browser's spelling of the target is the target."""

    def test_browser_spellings_of_the_target_start(self) -> None:
        """An empty path, a fragment, a default port, case and a Unicode path all match."""
        for target, sent in (
            ("https://a.example", "https://a.example/"),
            ("https://a.example/page#section", "https://a.example/page"),
            ("https://a.example:443/x", "https://a.example/x"),
            ("https://A.Example/x", "https://a.example/x"),
            ("https://a.example/caf\u00e9?q=\u00fc", "https://a.example/caf%C3%A9?q=%C3%BC"),
            ("https://b\u00fccher.example/", "https://xn--bcher-kva.example/"),
        ):
            with self.subTest(target=target):
                policy = session.Policy(target=target, token="t")  # noqa: S106
                self.assertTrue(policy.check("navigate", "", sent, 0))
                self.assertIsNone(policy.blocked)

    def test_other_urls_still_do_not_start(self) -> None:
        """Another path or port on the same host is not the target."""
        for sent in ("https://a.example/other", "https://a.example:8443/", "http://a.example/"):
            with self.subTest(sent=sent):
                policy = session.Policy(target="https://a.example", token="t")  # noqa: S106
                self.assertFalse(policy.check("navigate", "", sent, 0))

    def test_ready_is_a_signal_not_a_navigation(self) -> None:
        """The guard's ready message sets the event and approves nothing."""
        policy = session.Policy(target=TARGET, token="t")  # noqa: S106
        self.assertTrue(policy.check("ready", "", "", 0))
        self.assertTrue(policy.ready.is_set())
        self.assertEqual(policy.approved, set())


class FakeRequest:
    """A Playwright request of the main document."""

    def __init__(
        self,
        url: str,
        before: FakeRequest | None = None,
        status: int = 200,
        kind: str = "text/html",
        method: str = "GET",
    ) -> None:
        """A request for url, redirected from before and answered with a kind document."""
        self.url = url
        self.method = method
        self.kind = kind
        self.redirected_from = before
        self.status = status

    def response(self) -> FakeResponse:
        """The response this request got."""
        return FakeResponse(self)

    def is_navigation_request(self) -> bool:
        """Every fake request is one."""
        return True


class FakeResponse:
    """The response to a FakeRequest."""

    def __init__(self, request: FakeRequest) -> None:
        """The response of request."""
        self.request = request
        self.status = request.status
        self.headers = {"content-type": request.kind}
        self.frame = MAIN

    def body(self) -> bytes:
        """The body, which names its type."""
        return self.request.kind.encode()


class FakeDownload:
    """A file the browser saves instead of showing it."""

    def __init__(self, url: str) -> None:
        """The download of url."""
        self.url = url


class FakeFrame:
    """The page's main frame, at the URL it navigated to."""

    url = "about:blank"


MAIN = FakeFrame()


class FakePage:
    """A page whose navigations follow a script: the requests a goto makes, or an error."""

    def __init__(
        self,
        hops: list[FakeRequest],
        error: Exception | None = None,
        then: Callable[[], object] | None = None,
        status: int = 0,
        poll: Callable[[], object] | None = None,
    ) -> None:
        """Navigate through hops on goto, then call then, or raise error before any commit.

        status is the navigation timing's responseStatus of the document;
        poll runs once the page's state is read, before it is returned.
        """
        self.hops = hops
        self.error = error
        self.then = then
        self.status = status
        self.poll = poll
        self.url = "about:blank"
        # What the document reports: its readyState, and its documentURI when
        # Firefox shows an error page in its place.
        self.ready = "complete"
        self.shown: str | None = None
        self.main_frame = MAIN
        self.calls: list[str] = []
        self.shots: list[dict[str, Any]] = []
        self.during_shot: Callable[[], object] | None = None
        self.size: list[int] | None = [2000, 3000]
        self.listener: Any = None
        self.navigated: Any = None
        self.downloaded: Any = None
        # Events the browser sent that Playwright has yet to deliver.
        self.queued: list[Callable[[], object]] = []

    def on(self, event: str, listener: Any) -> None:  # noqa: ANN401
        """Keep the listener of event."""
        if event == "response":
            self.listener = listener
        elif event == "download":
            self.downloaded = listener
        else:
            self.navigated = listener

    def wait_for_timeout(self, _timeout: float) -> None:
        """Deliver the queued events, as any call that waits on Playwright does."""
        while self.queued:
            self.queued.pop(0)()

    def commit(self, url: str) -> None:
        """Report a navigation of the main frame to url, as Playwright does after its response."""
        self.url = MAIN.url = url
        self.navigated(MAIN)

    def goto(self, url: str, **_options: Any) -> None:  # noqa: ANN401
        """Run the scripted navigation."""
        self.calls.append(url)
        if self.error is not None:
            raise self.error
        for hop in self.hops:
            self.listener(FakeResponse(hop))
        if self.hops:
            self.commit(self.hops[-1].url)
        if self.then is not None:
            self.then()

    def evaluate(self, script: str, *_args: Any) -> Any:  # noqa: ANN401
        """A settled page, its size, or its source."""
        if script == session.PAGE_SIZE:
            return self.size
        if "outerHTML" in script and "ready" not in script:
            return "<html><body><p>page</p></body></html>"
        state = {
            "ready": self.ready,
            "size": 10,
            "text": 500,
            "challenge": False,
            "status": self.status,
            "type": "text/html",
            "uri": self.shown or self.url,
        }
        if self.poll is not None:
            self.poll()
        return state

    def screenshot(self, **options: Any) -> None:  # noqa: ANN401
        """Write a stand-in image and keep the options."""
        self.shots.append(options)
        options["path"].write_bytes(b"PNG")
        if self.during_shot is not None:
            self.during_shot()

    def answer(self, request: FakeRequest) -> None:
        """Answer a navigation that leaves the page as it is, such as a download."""
        self.listener(FakeResponse(request))

    def save(self, request: FakeRequest) -> None:
        """Report the last answer, request's, as a download."""
        self.downloaded(FakeDownload(request.url))

    def load(self, request: FakeRequest, status: int) -> None:
        """Commit a document the page navigated to itself, with its timing status."""
        self.listener(FakeResponse(request))
        self.commit(request.url)
        self.status = status


class FakeContext:
    """A browser context with one page."""

    def __init__(self, page: FakePage) -> None:
        """The context of page."""
        self.pages = [page]
        self.cookies: list[Any] = []

    def add_cookies(self, cookies: list[Any]) -> None:
        """Record the cookies."""
        self.cookies += cookies


class DriveTest(unittest.TestCase):
    """_drive's order and its result, with the browser scripted."""

    def setUp(self) -> None:
        """A policy for TARGET and a work directory; no settle waits."""
        self.policy = session.Policy(target=TARGET, token="t")  # noqa: S106
        self.work = Path(tempfile.mkdtemp(prefix="browser-fetch-test-"))
        self.addCleanup(__import__("shutil").rmtree, self.work)
        for name, value in (("POLL_SECONDS", 0), ("GUARD_SECONDS", 0.2)):
            patch = unittest.mock.patch.object(session, name, value)
            patch.start()
            self.addCleanup(patch.stop)

    def drive(self, page: FakePage, screenshot: str | None = None) -> dict[str, Any]:
        """Run _drive on page with one cookie."""
        request = {
            "workdir": str(self.work),
            "cookies": [{"name": "a", "value": "1"}],
            "screenshot": screenshot,
        }
        return session.drive(
            FakeContext(page),  # type: ignore[arg-type]
            request,
            self.policy,
            [],
            time.monotonic() + 5,
        )

    def test_no_navigation_before_the_guard_is_ready(self) -> None:
        """Without the guard's ready, nothing is navigated and the session fails."""
        page = FakePage([FakeRequest(TARGET)])
        with self.assertRaisesRegex(session.SessionError, "guard did not start"):
            self.drive(page)
        self.assertEqual(page.calls, [])

    def test_navigation_after_ready(self) -> None:
        """Once ready, the target loads and its page is the result."""
        self.policy.ready.set()
        result = self.drive(FakePage([FakeRequest(TARGET)]))
        self.assertEqual((result["url"], result["status"], result["cookies"]), (TARGET, 200, 1))

    def test_screenshot_of_a_page_it_loaded(self) -> None:
        """A page gets a screenshot when asked for; an HTTP error gets none."""
        for wanted, status, full in (
            ("window", 200, [False]),
            ("full", 200, [True]),
            (None, 200, []),
            ("full", 404, []),
        ):
            with self.subTest(wanted=wanted, status=status):
                self.policy.ready.set()
                page = FakePage([FakeRequest(TARGET, status=status)], status=status)
                self.drive(page, wanted)
                self.assertEqual([shot["full_page"] for shot in page.shots], full)

    def test_full_page_fits_what_the_browser_captures(self) -> None:
        """A page past the pixel limit is cut there with a warning; one without a body is not."""
        limit = session.SCREENSHOT_PIXELS
        cut = {"x": 0, "y": 0, "width": 2000, "height": limit}
        for size, full, clip in (
            ([2000, limit], True, None),
            ([2000, limit + 1], True, cut),
            (None, False, None),
        ):
            with self.subTest(size=size):
                self.policy.ready.set()
                page = FakePage([FakeRequest(TARGET)])
                page.size = size
                result = self.drive(page, "full")
                self.assertEqual((page.shots[0]["full_page"], page.shots[0]["clip"]), (full, clip))
                self.assertTrue(result["screenshot"])
                self.assertEqual(bool(result["warnings"]), clip is not None)

    def test_a_failed_screenshot_keeps_the_page(self) -> None:
        """An image the browser refuses, or of a page that moved on, is only a warning."""

        def refuse() -> None:
            msg = "Protocol error"
            raise PlaywrightError(msg)

        def fill() -> None:
            raise OSError(errno.ENOSPC, "No space left on device")

        for during, reason in (
            (refuse, "Protocol error"),
            (fill, "No space left"),
            (None, "navigated"),
        ):
            with self.subTest(reason=reason):
                self.policy.ready.set()
                page = FakePage([FakeRequest(TARGET)])
                page.during_shot = during or (lambda page=page: page.load(FakeRequest(TARGET), 200))
                result = self.drive(page, "window")
                self.assertEqual((result["url"], result["status"]), (TARGET, 200))
                self.assertIn(reason, result["warnings"][0])
                self.assertFalse(result["screenshot"])
                self.assertEqual(list(self.work.glob("*.png")), [])

    def test_navigation_blocked_during_the_screenshot_is_reported(self) -> None:
        """A page that leaves the host while it is captured is a redirect, not a page."""
        self.policy.ready.set()
        leave = "https://b.example/next"
        page = FakePage([FakeRequest(TARGET)])
        page.during_shot = lambda: self.policy.check("navigate", TARGET, leave, 0)
        result = self.drive(page, "window")
        self.assertEqual(result["blocked"], {"origin": TARGET, "target": leave, "status": 200})
        self.assertEqual(list(self.work.glob("*.png")), [])

    def test_unguarded_cross_host_redirect_is_blocked_afterwards(self) -> None:
        """A hop the guard never saw is still refused from the redirect chain."""
        self.policy.ready.set()
        first = FakeRequest(TARGET, status=302)
        result = self.drive(FakePage([first, FakeRequest("https://b.example/landing", first)]))
        self.assertEqual(
            result["blocked"],
            {"origin": TARGET, "target": "https://b.example/landing", "status": 302},
        )

    def test_verify_blocks_downgrade_to_earlier_approved_http_target(self) -> None:
        """A final URL that downgraded from https to an earlier approved http URL is refused."""
        plain = "http://a.example/start"
        secure = "https://a.example/secure"
        self.policy = session.Policy(target=plain, token="t")  # noqa: S106
        self.policy.ready.set()
        self.policy.check("navigate", "", plain, 0)
        self.policy.check("redirect", plain, secure, 301)
        first = FakeRequest(plain, status=301)
        page = FakePage([first, FakeRequest(secure, first)])
        page.then = lambda: setattr(page, "url", plain)
        result = self.drive(page)
        self.assertEqual(result["blocked"], {"origin": secure, "target": plain, "status": 200})

    def test_verify_allows_a_page_whose_https_navigation_never_commits(self) -> None:
        """An http page stays valid when its https navigation answers without replacing it."""
        plain = "http://a.example/start"
        secure = "https://a.example/download"
        self.policy = session.Policy(target=plain, token="t")  # noqa: S106
        self.policy.ready.set()
        self.policy.check("navigate", "", plain, 0)
        self.policy.check("navigate", plain, secure, 0)
        page = FakePage([FakeRequest(plain)])
        page.then = lambda: page.answer(FakeRequest(secure, status=204))
        result = self.drive(page)
        self.assertNotIn("blocked", result)

    def test_a_page_that_starts_a_download_keeps_its_own_document(self) -> None:
        """The page's type and source are reported, not those of the download it started."""
        self.policy.ready.set()
        file = FakeRequest("https://a.example/file.zip", kind="application/zip")
        for pushes in (False, True):
            with self.subTest(pushes=pushes):
                page = FakePage([FakeRequest(TARGET)])

                def then(page: FakePage = page, *, pushes: bool = pushes) -> None:
                    page.answer(file)
                    if pushes:
                        page.commit(TARGET)

                page.then = then
                result = self.drive(page)
                self.assertEqual((result["url"], result["contentType"]), (TARGET, "text/html"))
                self.assertTrue(result["html"])

    def test_a_reload_that_changes_the_type_reports_the_new_document(self) -> None:
        """A same-URL navigation that replaced the page is reported with its own response."""
        self.policy.ready.set()
        kind = "application/json"
        hop = FakeRequest("https://a.example/hop", status=302)
        for name, again in (
            ("reload", FakeRequest(TARGET, kind=kind)),
            ("redirect", FakeRequest(TARGET, hop, kind=kind)),
        ):
            with self.subTest(case=name):
                page = FakePage([FakeRequest(TARGET)])
                page.then = lambda page=page, again=again: page.load(again, 200)
                result = self.drive(page)
                self.assertEqual((result["url"], result["contentType"]), (TARGET, kind))
                self.assertNotIn("html", result)
                self.assertEqual((self.work / "page.body").read_bytes(), kind.encode())

    def test_a_download_after_other_navigations_keeps_the_page(self) -> None:
        """A changed URL or an earlier 204 does not hide that a download left the page."""
        plain = "http://a.example/start"
        moved = "http://a.example/start?x=1"
        file = FakeRequest("https://a.example/file.zip", kind="application/zip")
        empty = FakeRequest("http://a.example/none", status=204)
        for name, final in (("push", moved), ("204", plain)):
            with self.subTest(case=name):
                self.policy = session.Policy(target=plain, token="t")  # noqa: S106
                self.policy.ready.set()
                self.policy.check("navigate", "", plain, 0)
                self.policy.check("navigate", plain, file.url, 0)
                page = FakePage([FakeRequest(plain)])

                def then(page: FakePage = page, name: str = name) -> None:
                    if name == "push":
                        page.commit(moved)
                    else:
                        page.answer(empty)
                    page.answer(file)

                page.then = then
                result = self.drive(page)
                self.assertNotIn("blocked", result)
                self.assertEqual((result["url"], result["contentType"]), (final, "text/html"))

    def test_a_refused_navigation_has_the_status_of_the_page_it_leaves(self) -> None:
        """A 204 the page got before does not stand in for the page's own status."""
        self.policy.ready.set()
        evil = "https://b.example/"
        page = FakePage([FakeRequest(TARGET, status=404)])

        def then() -> None:
            page.answer(FakeRequest("https://a.example/none", status=204))
            self.policy.check("navigate", TARGET, evil, 0)

        page.then = then
        result = self.drive(page)
        self.assertEqual(result["blocked"], {"origin": TARGET, "target": evil, "status": 404})

    def test_a_refusal_waits_for_the_page_it_leaves(self) -> None:
        """A page that came and left the host between two events gives its own status."""
        self.policy.ready.set()
        other, leave = "https://a.example/other", "https://b.example/"
        page = FakePage([FakeRequest(TARGET, status=403)])

        def then() -> None:
            page.queued.append(lambda: page.load(FakeRequest(other), 200))
            self.policy.check("navigate", other, leave, 0)

        page.then = then
        result = self.drive(page)
        self.assertEqual(result["blocked"], {"origin": other, "target": leave, "status": 200})

    def test_a_same_url_answer_without_a_document_keeps_the_page(self) -> None:
        """A hash change after a same-URL download or 204 does not make that the page."""
        self.policy.ready.set()
        file = FakeRequest(TARGET, kind="application/zip", method="POST")
        empty = FakeRequest(TARGET, status=204, kind="application/none")
        for name, answer, steps in (
            ("download", file, ("save", "hash")),
            ("late download", file, ("hash", "save")),
            ("204", empty, ("hash",)),
        ):
            with self.subTest(case=name):
                page = FakePage([FakeRequest(TARGET)])

                def then(
                    page: FakePage = page,
                    answer: FakeRequest = answer,
                    steps: tuple[str, ...] = steps,
                ) -> None:
                    page.answer(answer)
                    for step in steps:
                        if step == "save":
                            page.save(answer)
                        else:
                            page.commit(TARGET + "#x")

                page.then = then
                result = self.drive(page)
                self.assertEqual((result["status"], result["contentType"]), (200, "text/html"))
                self.assertTrue(result["html"])

    def test_a_page_that_reloads_as_the_file_gives_the_file(self) -> None:
        """The target's own download is what was asked for, whatever page came before it."""
        self.policy.ready.set()
        moved = "https://a.example/files/1"
        hop = FakeRequest(TARGET, status=302)
        for name, file, kind in (
            ("reload", FakeRequest(TARGET, kind="application/zip"), "application/zip"),
            ("html", FakeRequest(TARGET, kind="text/html; a=file"), "text/html; a=file"),
            ("redirect", FakeRequest(moved, hop, kind="application/zip"), "application/zip"),
        ):
            with self.subTest(case=name):
                page = FakePage([FakeRequest(TARGET, status=403)], status=403)

                def then(page: FakePage = page, file: FakeRequest = file) -> None:
                    page.answer(file)
                    page.save(file)

                page.then = then
                result = self.drive(page, "window")
                self.assertEqual(
                    (result["url"], result["status"], result["contentType"]),
                    (file.url, 200, kind),
                )
                self.assertNotIn("html", result)
                self.assertEqual((self.work / "page.body").read_bytes(), kind.encode())
                self.assertFalse(result["screenshot"])
                self.assertIn("downloaded the file", result["warnings"][0])

    def test_a_page_that_commits_during_the_screenshot_drops_it(self) -> None:
        """A response from before the capture may replace the page during it."""
        self.policy.ready.set()
        slow = FakeRequest("https://a.example/slow")
        page = FakePage([FakeRequest(TARGET)])
        page.then = lambda: page.answer(slow)
        page.during_shot = lambda: page.commit(slow.url)
        result = self.drive(page, "window")
        self.assertEqual((result["url"], result["screenshot"]), (TARGET, False))
        self.assertEqual(list(self.work.glob("*.png")), [])

    def test_a_hop_found_afterwards_leaves_the_page_not_a_204(self) -> None:
        """The final check names the page an unguarded hop left, with its status."""
        self.policy.ready.set()
        evil = "https://b.example/"
        page = FakePage([FakeRequest(TARGET, status=404)])

        def then() -> None:
            page.answer(FakeRequest("https://a.example/none", status=204))
            page.load(FakeRequest(evil), 200)

        page.then = then
        result = self.drive(page)
        self.assertEqual(result["blocked"], {"origin": TARGET, "target": evil, "status": 404})

    def test_a_reload_that_never_commits_keeps_the_page(self) -> None:
        """A same-URL navigation answered 204 leaves the page and its response."""
        self.policy.ready.set()
        page = FakePage([FakeRequest(TARGET)])
        page.then = lambda: page.answer(FakeRequest(TARGET, status=204, kind=""))
        result = self.drive(page)
        self.assertEqual((result["status"], result["contentType"]), (200, "text/html"))

    def test_verify_blocks_a_return_to_http_from_a_committed_https_page(self) -> None:
        """An https page that replaced the http one may not give way to it again."""
        plain = "http://a.example/start"
        secure = "https://a.example/next"
        self.policy = session.Policy(target=plain, token="t")  # noqa: S106
        self.policy.ready.set()
        self.policy.check("navigate", "", plain, 0)
        self.policy.check("navigate", plain, secure, 0)
        page = FakePage([FakeRequest(plain), FakeRequest(secure)])
        page.then = lambda: page.commit(plain)
        result = self.drive(page)
        self.assertEqual(result["blocked"], {"origin": secure, "target": plain, "status": 200})

    def test_a_frame_may_send_the_page_back_to_the_target(self) -> None:
        """A cross-host frame may navigate the page to an approved URL, not to another one."""
        policy = session.Policy(target=TARGET, token="t")  # noqa: S106
        self.assertTrue(policy.check("navigate", "", TARGET, 0))
        self.assertTrue(policy.check("navigate", "https://widget.example/frame", TARGET, 0))
        self.assertFalse(policy.check("redirect", "https://widget.example/frame", TARGET, 302))

    def test_a_frame_may_not_send_the_page_to_its_own_host(self) -> None:
        """A cross-host frame vouches for no host; the refused hop is the page's."""
        frame, own = "https://widget.example/frame", "https://widget.example/x"
        plain, secure = "http://a.example/start", "https://a.example/secure"
        for name, target, upgrade, left in (
            ("https", TARGET, None, TARGET),
            ("upgraded", plain, secure, secure),
        ):
            with self.subTest(case=name):
                policy = session.Policy(target=target, token="t")  # noqa: S106
                self.assertTrue(policy.check("navigate", "", target, 0))
                if upgrade is not None:
                    self.assertTrue(policy.check("redirect", target, upgrade, 301))
                self.assertFalse(policy.check("navigate", frame, own, 0))
                self.assertEqual(policy.blocked, {"origin": left, "target": own, "status": 0})

    def test_verify_allows_legitimate_http_to_https_redirect_after_upgrade(self) -> None:
        """An http target upgraded to https passes verification of its initial redirect chain."""
        plain = "http://a.example/start"
        secure = "https://a.example/secure"
        self.policy = session.Policy(target=plain, token="t")  # noqa: S106
        self.policy.ready.set()
        self.policy.check("navigate", "", plain, 0)
        self.policy.check("redirect", plain, secure, 301)
        first = FakeRequest(plain, status=301)
        result = self.drive(FakePage([first, FakeRequest(secure, first)]))
        self.assertNotIn("blocked", result)
        self.assertEqual((result["url"], result["status"]), (secure, 200))

    def test_verify_blocks_committed_downgrade_response(self) -> None:
        """A committed downgrade response after an https upgrade is caught even if earlier."""
        plain = "http://a.example/start"
        secure = "https://a.example/secure"
        self.policy = session.Policy(target=plain, token="t")  # noqa: S106
        self.policy.ready.set()
        self.policy.check("navigate", "", plain, 0)
        self.policy.check("redirect", plain, secure, 301)
        first = FakeRequest(plain, status=301)
        result = self.drive(FakePage([first, FakeRequest(secure, first), FakeRequest(plain)]))
        self.assertEqual(result["blocked"], {"origin": secure, "target": plain, "status": 200})

    def test_verify_blocks_unguarded_cross_host_detour_that_returns(self) -> None:
        """An unguarded cross-host document response is caught even after returning."""
        self.policy.ready.set()
        evil = "https://b.example/evil"
        result = self.drive(FakePage([FakeRequest(TARGET), FakeRequest(evil), FakeRequest(TARGET)]))
        self.assertEqual(result["blocked"], {"origin": TARGET, "target": evil, "status": 200})

    def test_verify_blocks_later_response_with_origin_status(self) -> None:
        """A later disallowed response reports the status of the document it leaves."""
        evil = "https://b.example/evil"
        plain = "http://a.example/start"
        secure = "https://a.example/secure"
        for name, requests, expected in (
            (
                "detour",
                [
                    FakeRequest(TARGET, status=404),
                    FakeRequest(evil, status=302),
                    FakeRequest(TARGET),
                ],
                {"origin": TARGET, "target": evil, "status": 404},
            ),
            (
                "jump",
                [FakeRequest(TARGET, status=403), FakeRequest(evil, status=200)],
                {"origin": TARGET, "target": evil, "status": 403},
            ),
        ):
            with self.subTest(case=name):
                self.policy = session.Policy(target=TARGET, token="t")  # noqa: S106
                self.policy.ready.set()
                result = self.drive(FakePage(requests))
                self.assertEqual(result["blocked"], expected)
        with self.subTest(case="downgrade"):
            self.policy = session.Policy(target=plain, token="t")  # noqa: S106
            self.policy.ready.set()
            self.policy.check("navigate", "", plain, 0)
            self.policy.check("redirect", plain, secure, 301)
            first = FakeRequest(plain, status=301)
            result = self.drive(
                FakePage([first, FakeRequest(secure, first, status=404), FakeRequest(plain)])
            )
            self.assertEqual(result["blocked"], {"origin": secure, "target": plain, "status": 404})

    def test_script_navigation_blocked_during_goto_has_the_documents_status(self) -> None:
        """A page's own cross-host navigation, refused before goto returns, reports its status.

        The hop has no HTTP status of its own; the redirect is reported with
        the HTTP status of the response that delivered the document it
        leaves, even when the navigation timing has none (0) or reading the
        page fails while it navigates.
        """
        leave = "https://b.example/next"

        def destroyed() -> None:
            raise RuntimeError("Execution context was destroyed")  # noqa: EM101, TRY003

        for sent, timing, poll in ((404, 0, None), (503, 503, destroyed)):
            with self.subTest(sent=sent, timing=timing):
                self.policy = session.Policy(target=TARGET, token="t")  # noqa: S106
                self.policy.ready.set()
                page = FakePage(
                    [FakeRequest(TARGET, status=sent)],
                    then=lambda: self.policy.check("navigate", TARGET, leave, 0),
                    status=timing,
                    poll=poll,
                )
                result = self.drive(page)
                self.assertEqual(
                    result["blocked"], {"origin": TARGET, "target": leave, "status": sent}
                )

    def test_script_navigation_blocked_after_a_later_load_has_that_documents_status(self) -> None:
        """A document loaded between two polls, which leaves the host at once, gives its status.

        The 200 page loads a same-host 404 page during the settle wait,
        and that page's navigation off the host is refused before the next
        poll: the 404 page's status, not the last poll's 200.
        """
        self.policy.ready.set()
        other, leave = "https://a.example/other", "https://b.example/next"
        polled: list[int] = []

        def after_first_poll() -> None:
            if polled:
                return
            polled.append(1)
            self.policy.check("navigate", TARGET, other, 0)
            page.load(FakeRequest(other, status=404), 404)
            self.policy.check("navigate", other, leave, 0)

        page = FakePage([FakeRequest(TARGET)], status=200, poll=after_first_poll)
        result = self.drive(page)
        self.assertEqual(result["blocked"], {"origin": other, "target": leave, "status": 404})

    def test_refused_navigation_of_a_page_no_response_made_is_a_failure(self) -> None:
        """With no main-document response there is no status to report, and none is made up."""
        self.policy.ready.set()
        page = FakePage(
            [], then=lambda: self.policy.check("navigate", TARGET, "https://b.example/", 0)
        )
        with self.assertRaisesRegex(session.SessionError, "no response made"):
            self.drive(page)

    def test_navigation_that_never_commits_is_a_failure(self) -> None:
        """A goto timeout on about:blank is an error, never an empty 200 page."""
        self.policy.ready.set()
        page = FakePage([], error=TimeoutError("Timeout 60000ms exceeded."))
        with self.assertRaisesRegex(session.SessionError, "no document.*Timeout 60000ms"):
            self.drive(page)
        self.assertFalse((self.work / "page.html").exists())

    def error_page(self, code: str, status: int) -> FakePage:
        """A target answered with status, shown as Firefox's error page code."""
        self.policy.ready.set()
        page = FakePage([FakeRequest(TARGET, status=status)])
        page.ready = "interactive"
        page.shown = f"about:neterror?e={code}&u=https%3A//a.example/start&c=UTF-8"
        return page

    def test_an_empty_error_response_returns_at_once_with_its_status(self) -> None:
        """An empty 4xx or 5xx document shows httpErrorPage or serverError: that response, now.

        nsDocumentOpenInfo swaps an empty error response for the error page
        while browser.http.blank_page_with_error_response.enabled is off, as
        on desktop; the response is still the page's, with no body.
        """
        for code, status in (("httpErrorPage", 404), ("serverError", 503)):
            with self.subTest(code=code):
                started = time.monotonic()
                result = self.drive(self.error_page(code, status))
                self.assertLess(time.monotonic() - started, 1)
                self.assertEqual((result["url"], result["status"]), (TARGET, status))
                self.assertNotIn("html", result)
                self.assertEqual((self.work / "page.body").read_bytes(), b"")

    def test_an_error_page_without_a_response_fails_at_once(self) -> None:
        """A proxy that refuses the browser shows proxyConnectFailure: a failure, not a 200 page."""
        self.policy.ready.set()
        page = FakePage([])
        page.url, page.ready = TARGET, "interactive"
        page.shown = "about:neterror?e=proxyConnectFailure&u=https%3A//a.example/start"
        started = time.monotonic()
        with self.assertRaisesRegex(session.SessionError, r"could not load.*proxyConnectFailure"):
            self.drive(page)
        self.assertLess(time.monotonic() - started, 1)
        self.assertFalse((self.work / "page.html").exists())


class EnvironmentTest(unittest.TestCase):
    """What the browser inherits."""

    def test_no_session_display_bus_or_runtime_dir(self) -> None:
        """The browser sees only the private display, never the user's X, Wayland or D-Bus."""
        hostile = {
            "DISPLAY": ":0",
            "XAUTHORITY": "/home/u/.Xauthority",
            "WAYLAND_DISPLAY": "wayland-0",
            "DBUS_SESSION_BUS_ADDRESS": "unix:path=/run/user/1000/bus",
            "XDG_RUNTIME_DIR": "/run/user/1000",
            "TZ": "Europe/Prague",
        }
        with unittest.mock.patch.dict(os.environ, hostile, clear=True):
            env = session.browser_env(Path("/state/home"), ":7")
        self.assertEqual(env["DISPLAY"], ":7")
        for key in ("XAUTHORITY", "WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR"):
            self.assertNotIn(key, env)
        self.assertEqual(env["TZ"], "Europe/Prague")
        self.assertEqual(env["HOME"], "/state/home")


class ProxyTest(unittest.TestCase):
    """The browser leaves through the proxy curl uses for the page (curl's lib/proxy.c)."""

    def test_curls_variables_in_curls_order(self) -> None:
        """https_proxy, HTTPS_PROXY, all_proxy, then ALL_PROXY; an empty one counts as unset."""
        a, b, c, d = (f"http://{name}.example:3128" for name in "abcd")
        for environ, server in (
            ({"ALL_PROXY": d}, d),
            ({"all_proxy": c, "ALL_PROXY": d}, c),
            ({"HTTPS_PROXY": b, "all_proxy": c, "ALL_PROXY": d}, b),
            ({"https_proxy": a, "HTTPS_PROXY": b, "all_proxy": c}, a),
            ({"https_proxy": "", "HTTPS_PROXY": "", "ALL_PROXY": d}, d),
            ({"http_proxy": a, "HTTP_PROXY": b}, None),
        ):
            with self.subTest(environ=environ):
                settings = session.proxy_settings(TARGET, environ)
                self.assertEqual(settings and settings["server"], server)

    def test_no_proxy_is_curls_and_never_handed_over(self) -> None:
        """The browser gets curl's proxy for the page, or none when curl goes direct; no bypass.

        Each case is one where Juggler's bypass test, the host's endsWith(entry),
        and curl's match_host disagree; NO_PROXY_CASES in test_curl holds curl's.
        """
        proxy = "http://proxy.example:3128"
        for page, no_proxy, server in (
            ("https://notexample.com/", "example.com", proxy),
            ("https://example.com/", ".example.com", None),
            ("https://example.com/", "*", None),
            ("https://example.com/", "other.example,", proxy),
            ("https://example.com/", "EXAMPLE.com", None),
            ("https://192.0.2.7/", "192.0.2.0/24", None),
        ):
            with self.subTest(page=page, no_proxy=no_proxy):
                settings = session.proxy_settings(page, {"ALL_PROXY": proxy, "no_proxy": no_proxy})
                self.assertEqual(settings, None if server is None else {"server": server})

    def test_schemes_firefox_takes(self) -> None:
        """Each of curl's proxy schemes as Firefox's, with curl's port when the URL has none.

        curl (lib/peer.c): no scheme is http, socks is SOCKS4, socks4a and
        socks5h are SOCKS4 and SOCKS5, and the port defaults to the scheme's
        defport (lib/protocol.c): 80 for http, 443 for https, 1080 for SOCKS.
        Playwright's Firefox takes http, https, socks4 and socks5, and reads
        an empty SOCKS port as NaN (ffBrowser.ts, toJugglerProxyOptions).
        """
        for given, server in (
            ("proxy.example:3128", "http://proxy.example:3128"),
            ("proxy.example", "http://proxy.example:80"),
            ("http://proxy.example", "http://proxy.example:80"),
            ("http://proxy.example:3128/path", "http://proxy.example:3128"),
            ("https://proxy.example", "https://proxy.example:443"),
            ("socks5h://proxy.example:1080", "socks5://proxy.example:1080"),
            ("SOCKS4A://proxy.example:1080", "socks4://proxy.example:1080"),
            ("socks5://proxy.example:1080", "socks5://proxy.example:1080"),
            ("socks://proxy.example:1080", "socks4://proxy.example:1080"),
            ("socks5h://proxy.example", "socks5://proxy.example:1080"),
            ("socks5://proxy.example", "socks5://proxy.example:1080"),
            ("socks4a://proxy.example", "socks4://proxy.example:1080"),
            ("socks4://proxy.example", "socks4://proxy.example:1080"),
            ("socks://proxy.example", "socks4://proxy.example:1080"),
        ):
            with self.subTest(given=given):
                self.assertEqual(
                    session.proxy_settings(TARGET, {"ALL_PROXY": given, "no_proxy": "b.example"}),
                    {"server": server},
                )

    def test_credentials_go_decoded(self) -> None:
        """An HTTP proxy's credentials go to Playwright's own fields, decoded as curl decodes them.

        curl's parse_proxy reads the URL's user and password decoded
        (CURLU_URLDECODE); Playwright keeps only the scheme and host of
        `server` (browserContext.ts, normalizeProxySettings).
        """
        for given, settings in (
            (
                "http://al%40ice:p%3Ass@proxy.example:3128",
                {"server": "http://proxy.example:3128", "username": "al@ice", "password": "p:ss"},
            ),
            (
                "https://bob@proxy.example",
                {"server": "https://proxy.example:443", "username": "bob", "password": ""},
            ),
        ):
            with self.subTest(given=given):
                self.assertEqual(session.proxy_settings(TARGET, {"ALL_PROXY": given}), settings)

    def test_socks_credentials_fail(self) -> None:
        """Playwright's Firefox cannot authenticate to SOCKS, so the browser fails, never goes bare.

        normalizeProxySettings throws for socks4 or socks5 with a username or
        password; curl authenticates (lib/socks.c).
        """
        for given in ("socks5h://alice:pw@proxy.example:1080", "socks4://alice@proxy.example"):
            with self.subTest(given=given), self.assertRaisesRegex(session.SessionError, "SOCKS"):
                session.proxy_settings(TARGET, {"ALL_PROXY": given})

    def test_a_proxy_firefox_cannot_reach_as_curl_does_fails(self) -> None:
        """An IPv6 proxy address, or a scheme curl refuses, fails the browser rather than diverge.

        Playwright hands Juggler the URL's hostname, which keeps an IPv6
        address in brackets; Gecko takes that for a name it cannot resolve.
        """
        for given, error in (
            ("socks5h://[2001:db8::1]:1080", "IPv6"),
            ("http://[2001:db8::1]:3128", "IPv6"),
            ("ftp://proxy.example:21", "ftp://"),
            ("http://proxy.example:99999", "port"),
        ):
            with self.subTest(given=given), self.assertRaisesRegex(session.SessionError, error):
                session.proxy_settings(TARGET, {"ALL_PROXY": given})
        direct = {"ALL_PROXY": "socks5h://[2001:db8::1]:1080", "no_proxy": "a.example"}
        self.assertIsNone(session.proxy_settings(TARGET, direct))

    def test_a_twin_curl_routes_otherwise_is_not_followed(self) -> None:
        """A redirect to the www. twin curl would reach through another proxy is reported instead.

        no_proxy=www.a.example names the twin alone (match_host: the entry is
        longer than a.example), so curl proxies a.example and goes direct to
        www.a.example, while the browser has one proxy for the fetch.
        """
        twin = "https://www.a.example/next"
        proxy = {"ALL_PROXY": "http://proxy.example:3128"}
        twin_direct = {**proxy, "no_proxy": "www.a.example"}
        split = session.Policy(target=TARGET, token="t", environ=twin_direct)  # noqa: S106
        self.assertFalse(split.check("redirect", TARGET, twin, 302))
        self.assertEqual(split.blocked, {"origin": TARGET, "target": twin, "status": 302})
        self.assertFalse(split.check("navigate", TARGET, twin, 0))
        alike = session.Policy(target=TARGET, token="t", environ=proxy)  # noqa: S106
        self.assertTrue(alike.check("redirect", TARGET, twin, 302))


@unittest.skipIf(
    tools.CURL.startswith("@"), "the source tree's tools are not store paths; run the package"
)
class CurlProxyTest(unittest.TestCase):
    """curl-impersonate itself, on loopback, against the proxy the browser is given."""

    def curl(self, proxy: str) -> subprocess.Popen[str]:
        """Start curl on TARGET through proxy; a.example resolves to a documentation address."""
        return subprocess.Popen(
            [
                tools.CURL,
                "--disable",
                "--silent",
                "--verbose",
                "--max-time",
                "5",
                "--resolve",
                "a.example:443:192.0.2.1",
                TARGET,
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            env={"PATH": "/var/empty", "ALL_PROXY": proxy},
        )

    def test_default_port_is_curls(self) -> None:
        """A proxy URL with no port: the browser's port is the one curl connects to."""
        for scheme in ("http", "https", "socks", "socks4", "socks4a", "socks5", "socks5h"):
            with self.subTest(scheme=scheme):
                proxy = f"{scheme}://127.0.0.1"
                _, log = self.curl(proxy).communicate(timeout=30)
                tried = re.search(r"Trying 127\.0\.0\.1:(\d+)", log)
                settings = session.proxy_settings(TARGET, {"ALL_PROXY": proxy}) or {}
                self.assertIsNotNone(tried, log)
                port = settings.get("server", "").rpartition(":")[2]
                self.assertEqual(port, tried and tried[1])

    def test_protocol_is_curls(self) -> None:
        """The browser speaks to the proxy in the protocol curl's first bytes show."""
        for scheme in ("http", "https", "socks", "socks4", "socks4a", "socks5", "socks5h"):
            with (
                self.subTest(scheme=scheme),
                socket.create_server(("127.0.0.1", 0)) as listener,
            ):
                listener.settimeout(20)
                proxy = f"{scheme}://127.0.0.1:{listener.getsockname()[1]}"
                running = self.curl(proxy)
                connection, _ = listener.accept()
                with connection:
                    connection.settimeout(20)
                    first = connection.recv(16)
                running.kill()
                running.communicate()
                spoken = {4: "socks4", 5: "socks5", 0x16: "https"}.get(first[0], "http")
                self.assertEqual(first.startswith(b"CONNECT "), spoken == "http")
                settings = session.proxy_settings(TARGET, {"ALL_PROXY": proxy})
                self.assertEqual(scheme_of(settings), spoken)

    def test_credentials_are_curls(self) -> None:
        """The credentials the browser gets are the ones curl sends the proxy."""
        with socket.create_server(("127.0.0.1", 0)) as listener:
            listener.settimeout(20)
            proxy = f"http://al%40ice:p%3Ass@127.0.0.1:{listener.getsockname()[1]}"
            running = self.curl(proxy)
            connection, _ = listener.accept()
            with connection:
                connection.settimeout(20)
                sent = b""
                while b"\r\n\r\n" not in sent:
                    chunk = connection.recv(4096)
                    if not chunk:
                        break
                    sent += chunk
            running.kill()
            running.communicate()
        found = re.search(rb"\r\nProxy-Authorization: Basic (\S+)\r\n", sent)
        self.assertIsNotNone(found, sent)
        settings = session.proxy_settings(TARGET, {"ALL_PROXY": proxy}) or {}
        self.assertEqual(
            base64.b64decode(found[1] if found else b"").decode(),
            f"{settings.get('username')}:{settings.get('password')}",
        )


def scheme_of(settings: dict[str, str] | None) -> str:
    """The scheme of Playwright's proxy server."""
    return (settings or {}).get("server", "").partition("://")[0]


CONFINED = """\
import errno, json, socket, subprocess, time
from pathlib import Path
from browser_fetch import browser, session, tools
work = Path(sys.argv[1])
(work / browser.NETWORK_READY).write_text("")
session.private_tmp([work])
session.await_network(work, time.monotonic() + 20)
session.loopback_up()
session.drop_capabilities()

def connect(address):
    family = socket.AF_INET6 if ":" in address else socket.AF_INET
    with socket.socket(family, socket.SOCK_STREAM) as probe:
        probe.settimeout(2)
        try:
            probe.connect((address, 80))
        except OSError as error:
            return errno.errorcode.get(error.errno, str(error.errno))
    return "connected"

out = {a: connect(a) for a in sys.argv[2:]}
rules = subprocess.run([tools.IP, "rule", "show"], capture_output=True, text=True)
out["rules"] = rules.stdout
print(json.dumps(out))
"""


class NetworkTest(unittest.TestCase):
    """The session's namespace treats local and private ranges as any other."""

    @classmethod
    def setUpClass(cls) -> None:
        """Skip, saying why, where the host cannot make the session's namespace."""
        require_namespaces()

    def test_no_range_is_refused(self) -> None:
        """Private addresses fail as a public one does without a route; no rule refuses them."""
        private = ["10.0.0.1", "100.96.0.9", "169.254.169.254", "172.16.0.1", "192.168.1.1"]
        with tempfile.TemporaryDirectory(prefix="browser-fetch-test-") as work:
            ran = run_in_namespace(
                CONFINED.replace("sys.argv[2:]", repr([*private, "93.184.215.14"])), Path(work)
            )
        self.assertEqual(ran.returncode, 0, ran.stderr)
        out = json.loads(ran.stdout)
        self.assertEqual(out["93.184.215.14"], "ENETUNREACH")
        for address in private:
            with self.subTest(address=address):
                self.assertEqual(out[address], "ENETUNREACH")
        self.assertNotIn("prohibit", out["rules"])
