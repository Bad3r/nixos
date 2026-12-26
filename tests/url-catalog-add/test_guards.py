# Copyright (c) 2026 Bad3r
"""End-to-end tests for scripts/url-catalog-add.py."""

from __future__ import annotations

import os
import runpy
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from datetime import UTC, datetime
from pathlib import Path
from typing import Any
from unittest import mock

from ruamel.yaml import YAML
from ruamel.yaml.scalarstring import DoubleQuotedScalarString

SOURCE = Path(sys.argv.pop(1) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2])
SUT = SOURCE / "scripts" / "url-catalog-add.py"


def make_yaml() -> YAML:
    """Return a round-trip YAML loader matching the script's configuration."""
    yaml = YAML()
    yaml.preserve_quotes = True
    return yaml


class UrlCatalogAddTest(unittest.TestCase):
    """Exercise SOPS guards, validation loops, formatting, and permission clamping."""

    def setUp(self) -> None:
        """Allocate an isolated workspace for each test case."""
        self.root = Path(tempfile.mkdtemp(prefix="url-catalog-add-"))
        self.addCleanup(shutil.rmtree, self.root)

    def _expect_eq(self, actual: object, expected: object, label: str) -> None:
        if actual != expected:
            self.fail(f"{label}: expected {expected!r}, got {actual!r}")

    def _expect_true(self, condition: bool, message: str) -> None:  # noqa: FBT001
        if not condition:
            self.fail(message)

    def _run(
        self,
        args: list[str],
        *,
        answers: list[str] | None = None,
        cwd: Path | None = None,
    ) -> subprocess.CompletedProcess[str]:
        env = {**os.environ, "NO_COLOR": "1", "TZ": "UTC"}
        stdin_text = "".join(f"{line}\n" for line in answers) if answers is not None else ""
        return subprocess.run(
            [sys.executable, str(SUT), *args],
            input=stdin_text,
            text=True,
            capture_output=True,
            cwd=cwd or self.root,
            env=env,
            check=False,
        )

    def _load(self, path: Path) -> Any:  # noqa: ANN401
        return make_yaml().load(path.read_text(encoding="utf-8"))

    def test_refuses_encrypted_sops_file(self) -> None:
        """A YAML file carrying sops metadata is rejected without modification."""
        catalog = self.root / "encrypted.yaml"
        original = "entries: []\nsops:\n  version: 3.9.0\n"
        catalog.write_text(original, encoding="utf-8")

        result = self._run([str(catalog)])
        self._expect_true(result.returncode != 0, "expected non-zero exit on encrypted file")
        self._expect_true(
            "encrypted" in result.stderr.lower(),
            f"expected encrypted error on stderr, got: {result.stderr!r}",
        )
        self._expect_eq(catalog.read_text(encoding="utf-8"), original, "encrypted file mutated")

    def test_refuses_non_mapping_or_non_list_entries(self) -> None:
        """Malformed roots and non-list entries fail without modifying the file."""
        list_root = self.root / "list-root.yaml"
        list_root.write_text("- item\n", encoding="utf-8")
        result = self._run([str(list_root)])
        self._expect_true(result.returncode != 0, "expected failure on list root")
        self._expect_true(
            "mapping" in result.stderr.lower(),
            f"expected mapping diagnostic, got: {result.stderr!r}",
        )
        self._expect_eq(list_root.read_text(encoding="utf-8"), "- item\n", "list root mutated")

        bad_entries = self.root / "bad-entries.yaml"
        bad_text = "schema_version: 1\nentries: not-a-list\n"
        bad_entries.write_text(bad_text, encoding="utf-8")
        result = self._run([str(bad_entries)])
        self._expect_true(result.returncode != 0, "expected failure on non-list entries")
        self._expect_true(
            "must be a YAML list" in result.stderr,
            f"expected entries list diagnostic, got: {result.stderr!r}",
        )
        self._expect_eq(
            bad_entries.read_text(encoding="utf-8"), bad_text, "bad entries file mutated"
        )

    def test_non_decrypted_secret_path_requires_confirmation(self) -> None:
        """Writing plaintext under secrets/ without decrypted_ prefix defaults to abort."""
        secrets_dir = self.root / "secrets"
        secrets_dir.mkdir()
        target = secrets_dir / "url-catalog.yaml"
        original = "schema_version: 1\nentries: []\n"
        target.write_text(original, encoding="utf-8")

        for answer in ("", "n"):
            result = self._run(["--no-confirm", str(target)], answers=[answer], cwd=self.root)
            self._expect_true(
                result.returncode != 0,
                f"expected abort for confirmation answer {answer!r}",
            )
            self._expect_true(
                "Aborted before writing plaintext" in result.stderr,
                f"missing abort diagnostic: {result.stderr!r}",
            )
            self._expect_eq(target.read_text(encoding="utf-8"), original, "target mutated on abort")

        decrypted = secrets_dir / "decrypted_url_catalog.yaml"
        answers = [
            "Safe Item",
            "",
            "Allowed plaintext target",
            "https://example.invalid",
            "docs",
            "",
            "",
            "",
            "",
            "",
        ]
        result = self._run(["--no-confirm", str(decrypted)], answers=answers)
        self._expect_eq(result.returncode, 0, f"decrypted_ path failed: {result.stderr}")
        self._expect_true(
            "non-decrypted path under secrets" not in result.stdout,
            "unexpected plaintext confirmation prompt for decrypted_ path",
        )

    def test_creates_and_appends_preserving_comments_and_quotes(self) -> None:
        """Initial creation and later append preserve comments, quotes, and leave no temps."""
        catalog = self.root / "nested" / "catalog.yaml"
        started = datetime.now(tz=UTC).date().isoformat()
        first_answers = [
            "My Test Service!",
            "",
            "Primary description",
            "https://example.invalid/app",
            "alpha, beta, alpha,  ",
            "",
            "none needed",
            "service-name.onion",
            "onion mirror",
            "",
            "active",
            "checked today",
        ]
        result = self._run(["--no-confirm", str(catalog)], answers=first_answers)
        self._expect_eq(result.returncode, 0, f"first run failed: {result.stderr}")

        finished = datetime.now(tz=UTC).date().isoformat()
        data = self._load(catalog)
        self._expect_eq(data["schema_version"], 1, "schema_version")
        self._expect_eq(data["owner"], "vx", "owner")
        self._expect_true(
            isinstance(data["updated_at"], DoubleQuotedScalarString),
            "updated_at must stay double-quoted",
        )
        self._expect_true(str(data["updated_at"]) in {started, finished}, "updated_at date")
        self._expect_eq(len(data["entries"]), 1, "entry count after create")
        entry = data["entries"][0]
        self._expect_eq(entry["id"], "my-test-service", "slugified default id")
        self._expect_eq(list(entry["tags"]), ["alpha", "beta"], "deduplicated tags")
        self._expect_eq(len(entry["mirrors"]), 1, "mirror count")
        self._expect_eq(entry["mirrors"][0]["url"], "service-name.onion", "mirror url")
        self._expect_eq(entry["mirrors"][0]["description"], "onion mirror", "mirror desc")
        self._expect_eq(entry["verification"]["status"], "active", "status")
        self._expect_true(
            str(entry["verification"]["last_checked"]) in {started, finished}, "last_checked date"
        )

        commented = 'review_note: "keep quoted"  # keep this comment\n' + catalog.read_text(
            encoding="utf-8"
        )
        catalog.write_text(commented, encoding="utf-8")

        second_answers = [
            "Second Item",
            "",
            "Unknown status entry",
            "example.org",
            "",
            "token",
            "API key",
            "",
            "unknown",
            "not verified",
        ]
        result = self._run(["--no-confirm", "-f", str(catalog)], answers=second_answers)
        self._expect_eq(result.returncode, 0, f"second run failed: {result.stderr}")

        raw_after = catalog.read_text(encoding="utf-8")
        self._expect_true("# keep this comment" in raw_after, "comment was not preserved")
        data_after = self._load(catalog)
        self._expect_eq(len(data_after["entries"]), 2, "entry count after append")
        self._expect_eq(data_after["entries"][0], entry, "original entry")
        self._expect_true(
            isinstance(data_after["review_note"], DoubleQuotedScalarString),
            "existing quoted scalar lost its style",
        )
        second = data_after["entries"][1]
        self._expect_eq(second["id"], "second-item", "second entry id")
        self._expect_true(
            second["verification"]["last_checked"] is None,
            "unknown status must set last_checked to null",
        )
        leftovers = [p.name for p in catalog.parent.iterdir() if p.name.startswith("decrypted_")]
        self._expect_eq(leftovers, [], "temporary decrypted_ files left behind")

    def test_interrupted_replacement_preserves_catalog(self) -> None:
        """The old file survives an unsuccessful replacement of private staged data."""
        helper = runpy.run_path(str(SUT))
        path = self.root / "catalog.yaml"
        original = b"entries: []\n"
        path.write_bytes(original)

        failure = OSError("fixture replacement failure")

        def fail_replace(src: Path, dest: Path) -> None:
            self._expect_eq(dest, path, "replacement target")
            self._expect_eq(path.read_bytes(), original, "original bytes")
            self._expect_eq(src.parent, path.parent, "temporary directory")
            self._expect_true(src.name.startswith("decrypted_"), "unsafe temporary name")
            self._expect_eq(stat.S_IMODE(src.stat().st_mode) & 0o077, 0, "temporary mode")
            self._expect_eq(self._load(src)["entries"], [], "staged content")
            raise failure

        with mock.patch.object(os, "replace", side_effect=fail_replace) as replace:
            try:
                helper["write_catalog"](path, helper["initial_catalog"](), helper["make_yaml"]())
            except OSError as err:
                self._expect_true(err is failure, "unexpected write error")
            else:
                self.fail("replacement failure was suppressed")
        replace.assert_called_once()
        self._expect_eq(path.read_bytes(), original, "original bytes")
        self._expect_eq(list(self.root.iterdir()), [path], "leftover files")

    def test_validation_reprompts_on_bad_inputs(self) -> None:
        """Invalid ID, duplicate ID, invalid URL, and invalid status all re-prompt."""
        catalog = self.root / "catalog.yaml"
        catalog.write_text(
            "schema_version: 1\nentries:\n  - id: existing-item\n",
            encoding="utf-8",
        )
        answers = [
            "Bad Title",
            "Bad_ID!",
            "existing-item",
            "second-item",
            "Validated entry",
            "not a url",
            "example.org",
            "",
            "",
            "",
            "",
            "maybe",
            "deprecated",
            "",
        ]
        result = self._run(["--no-confirm", str(catalog)], answers=answers)
        self._expect_eq(result.returncode, 0, f"validation run failed: {result.stderr}")
        self._expect_true(
            "Use lowercase letters, digits, and hyphens" in result.stdout,
            "missing invalid id message",
        )
        self._expect_true(
            "Entry id already exists: existing-item" in result.stdout,
            "missing duplicate id message",
        )
        self._expect_true(
            "Enter a URL or domain" in result.stdout,
            "missing invalid url message",
        )
        self._expect_true(
            "Choose one of: active, unknown, broken, deprecated" in result.stdout,
            "missing invalid status message",
        )
        entry = self._load(catalog)["entries"][1]
        self._expect_eq(entry["id"], "second-item", "validated id")
        self._expect_eq(entry["primary_url"], "example.org", "validated url")
        self._expect_eq(entry["verification"]["status"], "deprecated", "validated status")

    def test_decline_confirmation_leaves_file_untouched(self) -> None:
        """Answering no at the final confirmation prompt skips writing."""
        catalog = self.root / "decline.yaml"
        original = "schema_version: 1\nentries: []\n"
        catalog.write_text(original, encoding="utf-8")
        answers = [
            "Declined",
            "",
            "Should not be saved",
            "https://example.invalid",
            "",
            "",
            "",
            "",
            "",
            "",
            "n",
        ]
        result = self._run([str(catalog)], answers=answers)
        self._expect_eq(result.returncode, 0, f"decline run failed: {result.stderr}")
        self._expect_true("No changes made." in result.stdout, "missing decline message")
        self._expect_eq(catalog.read_text(encoding="utf-8"), original, "declined file mutated")

    def test_clamps_permissions_to_owner_only(self) -> None:
        """Pre-existing group/world-readable catalog mode is clamped to 0600 on write."""
        catalog = self.root / "loose.yaml"
        catalog.write_text("schema_version: 1\nentries: []\n", encoding="utf-8")
        catalog.chmod(0o644)
        answers = [
            "Perm Check",
            "",
            "Clamps loose mode",
            "https://example.invalid",
            "",
            "",
            "",
            "",
            "",
            "",
        ]
        result = self._run(["--no-confirm", str(catalog)], answers=answers)
        self._expect_eq(result.returncode, 0, f"perm check run failed: {result.stderr}")
        mode = stat.S_IMODE(catalog.stat().st_mode)
        self._expect_eq(mode, 0o600, f"expected 0o600, got {oct(mode)}")


if __name__ == "__main__":
    unittest.main(verbosity=2)
