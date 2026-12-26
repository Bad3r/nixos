# Copyright (c) 2026 Bad3r
"""Tests for scripts/update-gecko-userscripts.py."""

from __future__ import annotations

import importlib.util
import json
import unittest
from pathlib import Path
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    from types import ModuleType

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "scripts" / "update-gecko-userscripts.py"
USERSCRIPT_PATH = REPO_ROOT / "modules" / "browsers" / "_gecko-nixpkgs-review-gha.user.js"
PINS_PATH = REPO_ROOT / "modules" / "browsers" / "_gecko-userscripts.json"


def load_script() -> ModuleType:
    """Import update-gecko-userscripts.py as a module."""
    spec = importlib.util.spec_from_file_location("update_gecko_userscripts", SCRIPT_PATH)
    if spec is None or spec.loader is None:
        msg = f"Could not load {SCRIPT_PATH}"
        raise RuntimeError(msg)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class ParseUserscriptMetaTest(unittest.TestCase):
    """parse_userscript_meta handles Violentmonkey metadata."""

    def setUp(self) -> None:
        """Load the script under test."""
        self.module = load_script()

    def _expect_equal(self, actual: Any, expected: Any, label: str) -> None:  # noqa: ANN401
        if actual != expected:
            self.fail(f"{label}: expected {expected!r}, got {actual!r}")

    def test_existing_vendored_userscript_matches_pinned_meta(self) -> None:
        """The checked-in userscript still parses identically to _gecko-userscripts.json."""
        pins = json.loads(PINS_PATH.read_text(encoding="utf-8"))
        expected = pins["nixpkgs-review-gha"]["meta"]
        actual = self.module.parse_userscript_meta(USERSCRIPT_PATH.read_text(encoding="utf-8"))
        self._expect_equal(actual, expected, "nixpkgs-review-gha meta")

    def test_resources_and_crlf(self) -> None:
        """Resources support both space and tab separators on CRLF input."""
        code = (
            "// ==UserScript==\r\n"
            "// @name        demo\r\n"
            "// @resource    icon    https://example.com/icon.png\r\n"
            "// @resource\tstyle\thttps://example.com/style.css\r\n"
            "// @match       https://github.com/*\r\n"
            "// ==/UserScript==\r\n"
        )
        meta = self.module.parse_userscript_meta(code)
        self._expect_equal(
            meta["resources"],
            {
                "icon": "https://example.com/icon.png",
                "style": "https://example.com/style.css",
            },
            "resources",
        )
        self._expect_equal(meta["match"], ["https://github.com/*"], "match")

    def test_bom_and_prefixed_metadata_match_violentmonkey(self) -> None:
        """Violentmonkey reads prefixed metadata even when it warns about the prefix."""
        code = "\ufeff// ==UserScript==\n// @name demo\n// note //@author Ada\n// ==/UserScript=="
        meta = self.module.parse_userscript_meta(code)
        self._expect_equal(meta["author"], "Ada", "author")


if __name__ == "__main__":
    unittest.main()
