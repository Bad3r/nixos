# Copyright (c) 2026 Bad3r
"""Fetched pages as numbered lines whose links carry numbered markers."""

from __future__ import annotations

import re
import urllib.parse
from dataclasses import dataclass
from html.parser import HTMLParser
from typing import TYPE_CHECKING, override

from browser_fetch import convert, urls

if TYPE_CHECKING:
    from collections.abc import Callable

LINK_START = "\u3010"
LINK_END = "\u3011"
LINK_SEPARATOR = "\u2020"
# Page text that looks like a link marker, whose bracket is swapped for a similar one.
QUOTED_MARKER = re.compile(rf"{LINK_START}(?=\d+{LINK_SEPARATOR})")
QUOTED_START = "\u3016"
# Stands for LINK_START in a real marker until its line is complete; no text may hold it.
OWN_START = "\ufdd0"
SEGMENT_CHARS = 1000
# The longest link text in a marker, so that with a host it still fits a segment.
LINK_CHARS = 700
# Unclosed lists and quotes nest without end, and each line repeats its indent.
MAX_INDENT = 20
LAST_CONTROL_CODE_POINT = 0x20
DELETE_CODE_POINT = 0x7F
HTML_TYPES = frozenset({"text/html", "application/xhtml+xml"})
VOID = frozenset(
    {
        "area",
        "base",
        "br",
        "col",
        "embed",
        "hr",
        "img",
        "input",
        "link",
        "meta",
        "source",
        "track",
        "wbr",
    }
)
SKIPPED_TAGS = frozenset(
    {
        "button",
        "canvas",
        "footer",
        "iframe",
        "nav",
        "noscript",
        "object",
        "script",
        "select",
        "style",
        "svg",
        "template",
        "textarea",
    }
)
OPTIONAL_END_TAGS = frozenset(
    {"dd", "dt", "li", "option", "p", "rp", "rt", "tbody", "td", "tfoot", "th", "thead", "tr"}
)
BLOCK_TAGS = frozenset(
    {
        "address",
        "article",
        "aside",
        "dd",
        "details",
        "dialog",
        "div",
        "dl",
        "dt",
        "fieldset",
        "figcaption",
        "figure",
        "form",
        "header",
        "hgroup",
        "hr",
        "main",
        "section",
        "summary",
        "table",
        "tr",
    }
)
TEX_ENCODINGS = frozenset({"application/x-tex", "tex", "latex"})
HEADINGS = {f"h{level}": level for level in range(1, 7)}


@dataclass(frozen=True)
class Rendered:
    """A page as numbered lines and the link table its markers number."""

    title: str
    lines: list[str]
    links: list[str]

    def numbered(self) -> str:
        """Return the lines as one text, each behind its number."""
        return "\n".join(f"L{number}: {line}" for number, line in enumerate(self.lines))


def _clean(text: str) -> str:
    text = text.translate({ord(LINK_START): " ", ord(LINK_END): " ", ord(LINK_SEPARATOR): " "})
    return " ".join(text.split())


def _visible(text: str) -> str:
    """Return the cleaned text, or nothing when it is only zero-width or icon-font characters."""
    text = _clean(text)
    return text if any(char.isprintable() and char != " " for char in text) else ""


@dataclass
class _Link:
    url: str | None
    parts: list[str]
    # Names a link without text, such as an icon or an image.
    label: str = ""
    # The first heading inside the link, which puts the link on a line of its own.
    heading: str | None = None
    drop_marker: bool = False


@dataclass
class _Math:
    """Where a formula starts in the open line or link, and its TeX when an attribute has it."""

    parts: list[str]
    start: int
    tex: str


@dataclass
class _List:
    ordered: bool
    items: int = 0


class _Renderer(HTMLParser):
    """HTML to numbered-line text with 【id†text†domain】 link markers."""

    def __init__(self, url: str) -> None:
        super().__init__(convert_charrefs=True)
        self.base = url
        self.host = urllib.parse.urlsplit(url).hostname
        self.lines: list[str] = []
        self.parts: list[str] = []
        self.marker: str | None = None
        self.heading: str | None = None
        self.lists: list[_List] = []
        # Where the open table row began in lines, and how many cells it has.
        self.row_start = 0
        self.cells = 0
        self.quote = 0
        self.pre = 0
        self.skip_tag: str | None = None
        self.skip_depth = 0
        self.in_title = False
        self.title: list[str] = []
        self.link: _Link | None = None
        self.math: _Math | None = None
        self.links: list[str] = []
        self.link_ids: dict[str, int] = {}

    def _prefix(self) -> str:
        prefix = "> " * min(self.quote, MAX_INDENT)
        if self.marker is not None:
            prefix += self.marker
            self.marker = None
        elif self.lists:
            prefix += "  " * (min(len(self.lists), MAX_INDENT) + 1)
        return prefix + (self.heading or "")

    def _flush(self) -> None:
        line = "".join(self.parts)
        self.parts = []
        line = line.rstrip() if self.pre else line.strip()
        if self.cells and not self.pre and not line.strip(" |"):
            line = ""
        line = QUOTED_MARKER.sub(QUOTED_START, line).replace(OWN_START, LINK_START)
        if line or self.pre:
            self.lines.append(self._prefix() + line if line else "")

    def _blank(self) -> None:
        if self.lines and self.lines[-1]:
            self.lines.append("")

    def _block(self, *, blank: bool = False) -> None:
        if self.link is not None:
            self.link.parts.append(" ")
            return
        self._flush()
        if blank:
            self._blank()

    def _text(self, text: str) -> None:
        if not self.pre:
            text = re.sub(r"\s+", " ", text)
            if not self.parts or self.parts[-1].endswith(" "):
                text = text.lstrip()
        if text:
            self.parts.append(text)

    def _link_url(self, href: str | None) -> str | None:
        if not href:
            return None
        try:
            url = urls.join(self.base, href.strip())
            parts = urllib.parse.urlsplit(url)
            _ = parts.port
            host = parts.hostname
            if parts.scheme.lower() not in {"http", "https"} or not host:
                return None
            if any(
                char.isspace()
                or ord(char) <= LAST_CONTROL_CODE_POINT
                or ord(char) == DELETE_CODE_POINT
                for char in host
            ):
                return None
            urls.request_host(url)
        except ValueError, urls.UrlError:
            return None
        return url

    def _close_link(self) -> None:
        link = self.link
        if link is None:
            return
        self.link = None
        raw = "".join(link.parts)
        text = _visible(raw) or link.label
        outer = self.heading
        if text and link.heading:
            self.heading = None
            self._flush()
            self.heading = link.heading
        if text:
            if raw[:1].isspace():
                self._text(" ")
            if link.url is None:
                self._text(text)
            else:
                number = self.link_ids.get(link.url)
                if number is None:
                    number = self.link_ids[link.url] = len(self.links)
                    self.links.append(link.url)
                host = urllib.parse.urlsplit(link.url).hostname or ""
                domain = "" if host == self.host else f"{LINK_SEPARATOR}{_clean(host)}"
                text, *rest = split_line(text, LINK_CHARS)
                self.parts.append(f"{OWN_START}{number}{LINK_SEPARATOR}{text}{domain}{LINK_END}")
                self.parts += [f" {part}" for part in rest]
            if raw[-1:].isspace():
                self._text(" ")
        if text and link.heading:
            self._block(blank=True)
            self.heading = outer
        if link.drop_marker:
            self._flush()
            self.marker = None

    def _skips(self, tag: str, values: dict[str, str | None]) -> bool:
        if tag in SKIPPED_TAGS or (tag.startswith("annotation") and not self._is_tex(tag, values)):
            return True
        if tag in OPTIONAL_END_TAGS:
            return False
        return "hidden" in values or values.get("aria-hidden") == "true"

    def _is_tex(self, tag: str, values: dict[str, str | None]) -> bool:
        encoding = (values.get("encoding") or "").lower()
        return tag == "annotation" and encoding in TEX_ENCODINGS

    def _open_math(self, values: dict[str, str | None]) -> None:
        parts = self.parts if self.link is None else self.link.parts
        self.math = _Math(parts, len(parts), " ".join((values.get("alttext") or "").split()))

    def _drop_formula(self) -> None:
        """Remove the formula's symbols, which its TeX replaces."""
        if self.math is not None:
            del self.math.parts[self.math.start :]

    def _open_tex(self) -> None:
        """Let the TeX about to be read stand for the formula, before any alttext."""
        self._drop_formula()
        if self.math is not None:
            self.math.tex = ""

    def _close_math(self) -> None:
        if self.math is not None and self.math.tex:
            self._drop_formula()
            self._inline(self.math.tex)
        self.math = None

    def _clear_marker(self) -> None:
        if self.link is None:
            self.marker = None
        else:
            self.link.drop_marker = True

    def _open_list_item(self) -> None:
        self._block()
        if not self.lists:
            self.lists.append(_List(ordered=False))
        current = self.lists[-1]
        current.items += 1
        bullet = f"{current.items}. " if current.ordered else "* "
        self.marker = "  " * min(len(self.lists), MAX_INDENT) + bullet
        if self.link is not None:
            self.link.drop_marker = False

    def _open_link(self, values: dict[str, str | None]) -> None:
        self._close_link()
        # An anchor that only names a place holds ordinary page text.
        if "href" not in values:
            return
        label = _clean(values.get("aria-label") or "") or _clean(values.get("title") or "")
        self.link = _Link(self._link_url(values.get("href")), [], label)

    def _open_list(self, *, ordered: bool) -> None:
        self._block()
        self.lists.append(_List(ordered=ordered))

    def _close_list_item(self) -> None:
        self._block()
        self._clear_marker()

    def _close_list(self) -> None:
        self._block()
        # An empty list leaves the marker of the item around it.
        if self.lists and self.lists[-1].items:
            self._clear_marker()
        if self.lists:
            self.lists.pop()
        if not self.lists:
            self._blank()

    def _open_quote(self) -> None:
        self._block()
        self.quote += 1

    def _close_quote(self) -> None:
        self._block()
        self.quote = max(self.quote - 1, 0)

    def _open_pre(self) -> None:
        self._block()
        self.pre += 1

    def _close_pre(self) -> None:
        self._block(blank=True)
        self.pre = max(self.pre - 1, 0)

    def _code(self) -> None:
        if not self.pre:
            self._inline("`")

    def _open_row(self) -> None:
        self._block()
        self.row_start, self.cells = len(self.lines), 0

    def _close_table(self) -> None:
        self._block(blank=True)
        self.cells = 0

    def _cell(self) -> None:
        # Empty cells count until a cell's own blocks have put the row on several lines.
        if self.parts or (self.cells and len(self.lines) == self.row_start):
            self._inline(" | ")
        self.cells += 1

    def _starts(self, tag: str, values: dict[str, str | None]) -> None:
        actions: dict[str, Callable[[], None]] = {
            "title": lambda: setattr(self, "in_title", True),
            "a": lambda: self._open_link(values),
            "math": lambda: self._open_math(values),
            "annotation": self._open_tex,
            "li": self._open_list_item,
            "ul": lambda: self._open_list(ordered=False),
            "ol": lambda: self._open_list(ordered=True),
            "blockquote": self._open_quote,
            "pre": self._open_pre,
            "code": self._code,
            "tr": self._open_row,
            "td": self._cell,
            "th": self._cell,
        }
        action = actions.get(tag)
        if action is not None:
            action()
        elif tag in HEADINGS:
            self._block()
            self.heading = "#" * HEADINGS[tag] + " "
            if self.link is not None:
                self.link.heading = self.link.heading or self.heading
        elif tag in BLOCK_TAGS or tag == "p":
            self._block()

    def _ends(self, tag: str) -> None:
        actions: dict[str, Callable[[], None]] = {
            "title": lambda: setattr(self, "in_title", False),
            "a": self._close_link,
            "math": self._close_math,
            "li": self._close_list_item,
            "p": lambda: self._block(blank=True),
            "table": self._close_table,
            "ul": self._close_list,
            "ol": self._close_list,
            "blockquote": self._close_quote,
            "pre": self._close_pre,
            "code": self._code,
        }
        action = actions.get(tag)
        if action is not None:
            action()
        elif tag in HEADINGS:
            self._block(blank=True)
            self.heading = None
        elif tag in BLOCK_TAGS:
            self._block()

    @override
    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if self.skip_tag is not None:
            if tag == self.skip_tag:
                self.skip_depth += 1
            return
        values = dict(attrs)
        if tag in VOID:
            self._void(tag, values)
        elif tag != "title" and self._skips(tag, values):
            self.skip_tag, self.skip_depth = tag, 1
        else:
            self._starts(tag, values)

    def _void(self, tag: str, values: dict[str, str | None]) -> None:
        if tag == "br":
            self._block()
        elif tag == "hr":
            self._block(blank=True)
        elif tag == "img" and self.link is not None and not self._skips(tag, values):
            self.link.label = self.link.label or _clean(values.get("alt") or "")
        elif tag == "base":
            url = self._link_url(values.get("href"))
            if url is not None:
                self.base = url

    def _inline(self, text: str) -> None:
        if self.link is not None:
            self.link.parts.append(text)
        else:
            self.parts.append(text)

    @override
    def handle_startendtag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        self.handle_starttag(tag, attrs)
        if tag not in VOID:
            self.handle_endtag(tag)

    @override
    def handle_endtag(self, tag: str) -> None:
        if self.skip_tag is None:
            self._ends(tag)
        elif tag == self.skip_tag:
            self.skip_depth -= 1
            if self.skip_depth == 0:
                self.skip_tag = None

    @override
    def handle_data(self, data: str) -> None:
        if self.skip_tag is not None:
            return
        if self.in_title:
            self.title.append(data)
        elif self.link is not None:
            self.link.parts.append(data)
        elif self.pre:
            first, *rest = data.split("\n")
            self._text(first)
            for segment in rest:
                self._flush()
                self._text(segment)
        else:
            self._text(data)

    def result(self) -> Rendered:
        """Return the rendered page."""
        self._close_link()
        self.pre = 0
        self._flush()
        lines = self.lines
        while lines and not lines[-1]:
            lines.pop()
        while lines and not lines[0]:
            lines.pop(0)
        return Rendered(_clean("".join(self.title)), lines, self.links)


def _break_at(line: str, limit: int) -> int:
    """Return where to cut the line: the last space within limit outside a link marker.

    Without one, cut before the last marker that starts within limit.
    """
    depth = 0
    cut = 0
    edge = 0
    for index, char in enumerate(line[: limit + 1]):
        if char == LINK_START:
            if depth == 0:
                edge = index
            depth += 1
        elif char == LINK_END:
            depth = max(depth - 1, 0)
        elif char.isspace() and depth == 0 and index:
            cut = index
    return cut or edge or limit


def split_line(line: str, limit: int = SEGMENT_CHARS) -> list[str]:
    """Return the line cut into segments of at most limit characters, at spaces when possible."""
    segments: list[str] = []
    while len(line) > limit:
        cut = _break_at(line, limit)
        head, line = line[:cut].rstrip(), line[cut:].lstrip()
        if head:
            segments.append(head)
    if line or not segments:
        segments.append(line)
    return segments


def render(url: str, content_type: str, body: str) -> Rendered:
    """Return the body as numbered-line text, long lines split into numbered segments."""
    if convert.is_html(content_type) or convert.media_type(content_type) in HTML_TYPES:
        renderer = _Renderer(url)
        renderer.feed(body.replace(OWN_START, ""))
        renderer.close()
        rendered = renderer.result()
    else:
        body = QUOTED_MARKER.sub(QUOTED_START, body)
        rendered = Rendered("", [line.rstrip() for line in body.splitlines()], [])
    lines = [segment for line in rendered.lines for segment in split_line(line)]
    return Rendered(rendered.title, lines, rendered.links)
