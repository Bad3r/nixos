# Copyright (c) 2026 Bad3r
"""Pages for web.run's open, click, find and screenshot, fetched through browser-fetch."""

from __future__ import annotations

import re
import time
import urllib.parse
from dataclasses import dataclass
from pathlib import Path

from browser_fetch import browser, convert, curl, tools, urls
from browser_fetch import cli as fetch_cli
from browser_fetch import cookies as jar
from browser_fetch import fetch as browser_fetch

# Room for curl and then the browser, inside a call's own deadline.
FETCH_DEADLINE_SECONDS = 100
MAX_REDIRECTS = 10
MAX_PAGE_BYTES = 5 * 1024 * 1024
# The largest body fetched. A PDF is used whole or not at all.
MAX_PDF_BYTES = 32 * 1024 * 1024
PDF_TYPE = "application/pdf"
HTML_TYPES = frozenset({"text/html", "application/xhtml+xml"})
LAST_CONTROL_CODE_POINT = 0x20
DELETE_CODE_POINT = 0x7F
_FAILURES = (
    browser_fetch.FetchError,
    browser.BrowserError,
    convert.ConversionError,
    curl.TransportError,
    jar.CookieError,
    urls.UrlError,
)


class FetchError(Exception):
    """A page could not be fetched."""


class InvalidURLError(FetchError):
    """A URL is not a plain http(s) URL."""


@dataclass(frozen=True)
class Page:
    """A fetched page: final URL, media type, decoded body (None when not text).

    A PDF keeps its bytes in data, for its pages to be rendered from and its
    text to be read. cut tells that the body is only the first MAX_PAGE_BYTES
    of a larger page. warnings are what browser-fetch could not do meanwhile,
    such as save a cookie.
    """

    url: str
    content_type: str
    body: str | None
    redirected: bool
    data: bytes | None = None
    cut: bool = False
    warnings: tuple[str, ...] = ()


def normalize_url(url: str) -> str:
    """Return the URL ready to request; refuse anything but a plain http(s) URL."""
    if "\\" in re.split(r"[?#]", url, maxsplit=1)[0] or any(
        ord(char) <= LAST_CONTROL_CODE_POINT or ord(char) == DELETE_CODE_POINT for char in url
    ):
        msg = "URLs with whitespace, control characters, or a backslash in the address are refused"
        raise InvalidURLError(msg)
    try:
        parts = urllib.parse.urlsplit(url)
    except ValueError as error:
        msg = f"malformed URL: {error}"
        raise InvalidURLError(msg) from None
    scheme = parts.scheme.lower()
    if scheme not in {"http", "https"}:
        msg = f"only http and https URLs can be opened, not {scheme or 'a relative URL'}"
        raise InvalidURLError(msg)
    if "@" in parts.netloc:
        msg = "URLs with user information are refused"
        raise InvalidURLError(msg)
    try:
        host = parts.hostname
        port = parts.port
    except ValueError as error:
        msg = f"malformed URL: {error}"
        raise InvalidURLError(msg) from None
    if not host:
        msg = "the URL names no host"
        raise InvalidURLError(msg)
    try:
        ascii_host = host.encode("idna").decode("ascii")
    except UnicodeError:
        msg = f"cannot encode the host name {host}"
        raise InvalidURLError(msg) from None
    netloc = f"[{ascii_host}]" if ":" in ascii_host else ascii_host
    if port is not None:
        netloc = f"{netloc}:{port}"
    safe = "/%:@!$&'()*+,;=~-._?"
    return urllib.parse.urlunsplit(
        (
            scheme,
            netloc,
            urllib.parse.quote(parts.path, safe=safe),
            urllib.parse.quote(parts.query, safe=safe),
            urllib.parse.quote(parts.fragment, safe=safe),
        )
    )


def cut_text(text: str) -> tuple[str, bool]:
    """Return the text's first MAX_PAGE_BYTES in UTF-8 and whether it goes on after them."""
    # A rendered page can hold half a surrogate pair, which Codex cannot read
    # as JSON; it becomes "?".
    encoded = text.encode("utf-8", "replace")
    return encoded[:MAX_PAGE_BYTES].decode("utf-8", "ignore"), len(encoded) > MAX_PAGE_BYTES


def _page(target: str, fetched: browser_fetch.Page, warnings: list[str]) -> Page:
    final = fetched.final_url or target
    content_type = convert.media_type(fetched.content_type)
    body = data = None
    cut = False
    if content_type == PDF_TYPE and fetched.saved_path is not None:
        saved = Path(fetched.saved_path)
        # curl's own limit does not cover a PDF that came through the browser.
        if saved.stat().st_size > MAX_PDF_BYTES:
            msg = f"the PDF is larger than {MAX_PDF_BYTES} bytes"
            raise FetchError(msg)
        data = saved.read_bytes()
    elif not convert.is_binary(content_type):
        body, cut = cut_text(fetched.text)
    return Page(
        final,
        content_type,
        body,
        redirected=urls.canonical(final, decode=False) != urls.canonical(target, decode=False),
        data=data,
        cut=cut,
        warnings=tuple(warnings),
    )


def fetch_page(url: str, deadline: float | None = None) -> Page:
    """Fetch an http(s) page, following redirects to other http(s) URLs.

    browser-fetch follows a redirect on the same host itself and reports one to
    another host, which is then fetched as a page of its own. The fetch ends by
    FETCH_DEADLINE_SECONDS or the caller's monotonic deadline, whichever comes first.
    An error names the warnings of the requests before it.
    """
    target = normalize_url(url)
    own = time.monotonic() + FETCH_DEADLINE_SECONDS
    until = own if deadline is None else min(own, deadline)
    warnings: list[str] = []
    try:
        return _follow(target, until, warnings)
    except FetchError as error:
        raise type(error)("; ".join([str(error), *warnings])) from None


def _follow(target: str, until: float, warnings: list[str]) -> Page:
    current = target
    for _ in range(MAX_REDIRECTS + 1):
        with fetch_cli.workspace() as workdir:
            settings = browser_fetch.Settings(
                curl=tools.CURL,
                browser=fetch_cli.camoucat(workdir),
                workdir=workdir,
                save_dir=workdir / "saved",
                raw=True,
                documents=False,
                max_bytes=MAX_PDF_BYTES,
                max_url_length=None,
                deadline=until - time.monotonic(),
            )
            try:
                fetched = browser_fetch.fetch(current, settings)
            except _FAILURES as error:
                warnings += getattr(error, "__notes__", [])
                raise FetchError(str(error)) from None
            warnings += fetched.warnings
            if fetched.outcome == "ok":
                return _page(target, fetched, warnings)
        if fetched.outcome == "http_error" or fetched.redirect_to is None:
            msg = f"HTTP {fetched.status} {fetched.status_text}"
            raise FetchError(msg)
        current = normalize_url(fetched.redirect_to)
    msg = f"more than {MAX_REDIRECTS} redirects to other hosts"
    raise FetchError(msg)


def pdf_text(data: bytes, until: float) -> str:
    """Return the PDF's text, converted by browser-fetch's document converter by until."""
    try:
        return convert.document_to_markdown(data, PDF_TYPE, until - time.monotonic())
    except convert.ConversionError as error:
        msg = f"the PDF's text could not be read: {error}"
        raise FetchError(msg) from None
