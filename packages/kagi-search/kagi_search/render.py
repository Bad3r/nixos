# Copyright (c) 2026 Bad3r
"""Fetched pages as browser-fetch's numbered lines."""

from __future__ import annotations

from typing import TYPE_CHECKING

from browser_fetch.lines import SEGMENT_CHARS, Rendered, split_line
from browser_fetch.lines import render as render_lines

if TYPE_CHECKING:
    from kagi_search.fetch import Page

__all__ = ["SEGMENT_CHARS", "Rendered", "render", "split_line"]


def render(page: Page) -> Rendered:
    """Return the page as numbered-line text and its link table."""
    return render_lines(page.url, page.content_type, page.body or "")
