# Copyright (c) 2026 Bad3r
"""URL checks and the redirect policy of Claude Code 2.1.319's WebFetch."""

from __future__ import annotations

import ipaddress
import re
import string
import unicodedata
from urllib.parse import SplitResult, quote, unquote, urljoin, urlsplit, urlunsplit

import idna

MAX_URL_LENGTH = 2000
MAX_REDIRECTS = 10
REDIRECT_STATUSES = frozenset({301, 302, 303, 307, 308})
DEFAULT_PORTS = {"http": 80, "https": 443}


class UrlError(Exception):
    """The URL is not one WebFetch fetches."""


def _whatwg_ipv4(host: str) -> str | None:
    """Return the dotted address the URL standard reads a numeric host as.

    None when the last label is not a number, so the host is a name; a
    numeric host the standard rejects raises UrlError.
    """
    labels = host.split(".")
    if labels[-1] == "" and len(labels) > 1:
        labels.pop()
    last = labels[-1]
    if not (last.isdigit() or re.fullmatch(r"0[xX][0-9a-fA-F]*", last)):
        return None
    numbers: list[int] = []
    for label in labels:
        # int() also reads signs and underscores.
        if not re.fullmatch(r"[0-9]+|0[xX][0-9a-fA-F]*", label):
            msg = "Invalid URL"
            raise UrlError(msg)
        try:
            if label[:2].lower() == "0x":
                numbers.append(int(label[2:] or "0", 16))
            elif len(label) > 1 and label.startswith("0"):
                numbers.append(int(label[1:], 8))
            else:
                numbers.append(int(label, 10))
        except ValueError:
            msg = "Invalid URL"
            raise UrlError(msg) from None
    if len(numbers) > 4 or any(n > 255 for n in numbers[:-1]):  # noqa: PLR2004
        msg = "Invalid URL"
        raise UrlError(msg)
    if numbers[-1] >= 256 ** (5 - len(numbers)):
        msg = "Invalid URL"
        raise UrlError(msg)
    value = numbers[-1] + sum(n * 256 ** (3 - i) for i, n in enumerate(numbers[:-1]))
    return str(ipaddress.IPv4Address(value))


def _whatwg_ipv6(host: str) -> str:
    """Return an IPv6 literal as the URL standard serializes it, without brackets.

    Hex pieces throughout, an embedded IPv4 address included, with the first
    longest run of two or more zero pieces compressed; a zone ID is invalid.
    """
    try:
        if "%" in host:
            raise ValueError  # noqa: TRY301 - one error for every invalid literal
        value = int(ipaddress.IPv6Address(host))
    except ValueError:
        msg = "Invalid URL"
        raise UrlError(msg) from None
    pieces = [(value >> (16 * (7 - i))) & 0xFFFF for i in range(8)]
    best, best_length, start = -1, 1, None
    for index, piece in enumerate([*pieces, 1]):
        if piece == 0 and start is None:
            start = index
        elif piece != 0 and start is not None:
            if index - start > best_length:
                best, best_length = start, index - start
            start = None
    if best < 0:
        return ":".join(f"{p:x}" for p in pieces)
    head = ":".join(f"{p:x}" for p in pieces[:best])
    tail = ":".join(f"{p:x}" for p in pieces[best + best_length :])
    return f"{head}::{tail}"


# ASCII characters that no host name holds; other characters can map to them.
_NOT_IN_A_NAME = re.compile(r"[\x00-\x20#%/:<>?@\[\\\]^|\x7f]")


def _u_label(label: str) -> str:
    """Return one mapped label with its Punycode decoded, or raise ValueError."""
    if not label.startswith("xn--"):
        return label
    decoded = label[4:].encode("ascii").decode("punycode")
    # Python also decodes text that its encoder never writes, such as a leading "-".
    if (
        decoded.isascii()
        or decoded.startswith("xn--")
        or decoded.encode("punycode").decode("ascii") != label[4:]
        or idna.uts46_remap(decoded, std3_rules=False) != decoded
    ):
        msg = "Punycode for a label that is not written so"
        raise ValueError(msg)
    return decoded


def _a_label(label: str, *, bidi: bool) -> str:
    """Return one decoded label in ASCII, or raise ValueError.

    idna.encode also refuses symbols such as emoji, which browsers accept. With
    a right-to-left label in the name, its rule holds for every label.
    """
    if bidi and label:
        idna.check_bidi(label, check_ltr=True)
    if label.isascii():
        return label
    idna.check_initial_combiner(label)
    if any(c in "\u200c\u200d" and not idna.valid_contextj(label, i) for i, c in enumerate(label)):
        msg = "misplaced joiner"
        raise ValueError(msg)
    return "xn--" + label.encode("punycode").decode("ascii")


def _ascii_name(host: str) -> str:
    """Return a non-ASCII name as its A-labels, or raise ValueError."""
    mapped = idna.uts46_remap(host, std3_rules=False)
    if not mapped or _NOT_IN_A_NAME.search(mapped):
        msg = "a character that no name holds"
        raise ValueError(msg)
    labels = [_u_label(label) for label in mapped.split(".")]
    bidi = any(unicodedata.bidirectional(c) in {"R", "AL", "AN"} for c in "".join(labels))
    return ".".join(_a_label(label, bidi=bidi) for label in labels)


def _ascii_host(parts: SplitResult) -> str:
    """Return the host as the URL standard serializes it: A-labels, numeric hosts dotted.

    It is read as written, because the lowercase of parts.hostname ends a word in
    a final sigma, which is another letter in a name.
    """
    host = parts.netloc.rpartition("@")[2]
    host = host[1:].partition("]")[0] if host.startswith("[") else host.partition(":")[0]
    if ":" in host:
        return _whatwg_ipv6(host)
    try:
        host = host if host.isascii() else _ascii_name(host)
    except ValueError:
        msg = "Invalid URL"
        raise UrlError(msg) from None
    return _whatwg_ipv4(host) or host.lower()


def request_host(url: str) -> str:
    """The URL's host as a request names it to curl: A-labels, a numeric host dotted."""
    return _ascii_host(urlsplit(url))


# The ASCII punctuation that browsers write as it is in each part of a URL.
_PLAIN_QUERY = "".join(set(string.punctuation) - set("\"'<>"))
_PLAIN_FRAGMENT = "".join(set(string.punctuation) - set('"<>`'))
_PLAIN_PATH = "".join(set(_PLAIN_FRAGMENT) - set("^{}"))

# What browsers drop around a URL: spaces and control characters.
_AROUND = "".join(map(chr, range(0x21)))

# A path segment of one or two dots.
_DOTS = re.compile(r"(?:^|(?<=/))(?:\.|%2e){1,2}(?=/|$)", re.IGNORECASE)


def _plain(url: str) -> str:
    """The URL with the slashes and dot segments a browser reads in it spelled plainly.

    Before the query, a backslash is a slash, and a segment's dots may be %2e.
    Spaces around the URL are dropped.
    """
    url = url.strip(_AROUND)
    end = re.search(r"[?#]", url)
    head, rest = (url[: end.start()], url[end.start() :]) if end else (url, "")
    return (
        _DOTS.sub(lambda dots: dots[0].lower().replace("%2e", "."), head.replace("\\", "/")) + rest
    )


def _resolve_dots(path: str) -> str:
    """The path without its "." and ".." segments, as the URL standard parses them."""
    segments = path.split("/")
    kept: list[str] = []
    for index, segment in enumerate(segments):
        if segment not in {".", ".."}:
            kept.append(segment)
            continue
        # The first segment is the empty one before the leading slash.
        if segment == ".." and len(kept) > 1:
            kept.pop()
        if index == len(segments) - 1:
            kept.append("")
    return "/".join(kept)


def _encoded(parts: SplitResult) -> SplitResult:
    """The URL's parts with what browsers encode in them encoded, and dot segments resolved.

    That is spaces, non-ASCII characters and some punctuation; an escape stays.
    """
    path, query, fragment = (
        quote(part, safe=safe, errors="surrogateescape")
        for part, safe in (
            (parts.path, _PLAIN_PATH),
            (parts.query, _PLAIN_QUERY),
            (parts.fragment, _PLAIN_FRAGMENT),
        )
    )
    return parts._replace(path=_resolve_dots(path), query=query, fragment=fragment)


def check_url(url: str, max_length: int | None = MAX_URL_LENGTH) -> str:
    """Return the URL to request, with its own scheme; raise UrlError otherwise.

    The host is written as the URL standard serializes it, so a Unicode name
    becomes its A-labels and a numeric host its dotted address, and the path is
    the one a browser requests: backslashes are slashes, dot segments are
    resolved, and what browsers encode is encoded. max_length is WebFetch's limit; None is no limit.
    """
    if max_length is not None and len(url) > max_length:
        msg = "Invalid URL"
        raise UrlError(msg)
    try:
        parts = urlsplit(_plain(url))
        port = parts.port
    except ValueError:
        msg = "Invalid URL"
        raise UrlError(msg) from None
    if parts.scheme not in DEFAULT_PORTS or not parts.hostname:
        msg = "Invalid URL"
        raise UrlError(msg)
    if parts.username is not None or parts.password is not None:
        msg = "Invalid URL"
        raise UrlError(msg)
    host = _ascii_host(parts)
    named = f"[{host}]" if ":" in host else host
    netloc = named if port in {None, DEFAULT_PORTS[parts.scheme]} else f"{named}:{port}"
    return urlunsplit(_encoded(parts)._replace(netloc=netloc))


# What stays unescaped once a path or query is decoded and encoded again.
_KEEP = "/!$&'()*+,;=:@~-._"


def join(base: str, location: str) -> str:
    """The URL browsers request for a Location that the page at base answers.

    Its dot segments are resolved, and what browsers encode is encoded.
    """
    location = _plain(location)
    parts = urlsplit(urljoin(base, location))
    relative = urlsplit(location)
    if relative.path[:1] not in {"", "/"} and not relative.scheme:
        # urljoin drops the empty segments of the path it puts together here.
        folder = urlsplit(base).path.rpartition("/")[0]
        parts = parts._replace(path=f"{folder}/{relative.path}")
    return urlunsplit(_encoded(parts))


def canonical(url: str, *, decode: bool = True) -> str:
    """The URL with spelling differences gone, for comparing two that name one resource.

    The scheme and host are lowercased, the host in A-labels, a default port
    and the fragment are dropped, an empty path is "/", its dot segments are
    resolved, and the path and query are decoded and encoded again, so
    Firefox's percent-encoding of a Unicode path matches the URL as written.
    Without decode an escape stays as it is, so %2F in a path is no slash and
    the relative links of two equal URLs resolve alike.
    """
    try:
        parts = urlsplit(_plain(url))
        port = parts.port
        host = _ascii_host(parts)
    except ValueError, UrlError:
        return url
    scheme = parts.scheme.lower()
    named = f"[{host}]" if ":" in host else host
    netloc = named if port in {None, DEFAULT_PORTS.get(scheme)} else f"{named}:{port}"
    parts = parts._replace(path=_resolve_dots(parts.path))
    if decode:
        parts = parts._replace(path=unquote(parts.path), query=unquote(parts.query))
    keep = _KEEP if decode else _KEEP + "%"
    # An argument's bytes that are not UTF-8 arrive as surrogates.
    path = quote(parts.path or "/", safe=keep, errors="surrogateescape")
    # Firefox writes an apostrophe in a query as %27.
    query = quote(parts.query, safe=keep.replace("'", "") + "?", errors="surrogateescape")
    return urlunsplit((scheme, netloc, path, query, ""))


def _port(parts: SplitResult) -> int | None:
    port = parts.port
    return None if port == DEFAULT_PORTS.get(parts.scheme) else port


def _strip_www(host: str) -> str:
    return host.removeprefix("www.")


def redirect_allowed(origin: str, target: str) -> bool:
    """Whether WebFetch follows a redirect from origin to target itself.

    Only a redirect to the same host, give or take a leading www., on the same
    port and without credentials is followed, on the same scheme or from http
    to https, which the built-in reaches by upgrading every URL; the rest are
    reported.
    """
    try:
        source, dest = urlsplit(origin), urlsplit(target)
        upgrade = (source.scheme, dest.scheme) == ("http", "https")
        if (dest.scheme != source.scheme and not upgrade) or _port(dest) != _port(source):
            return False
        hosts = {_strip_www(_ascii_host(parts)) for parts in (source, dest)}
    except ValueError, UrlError:
        return False
    if dest.username is not None or dest.password is not None:
        return False
    return len(hosts) == 1
