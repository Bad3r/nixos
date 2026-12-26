# Copyright (c) 2026 Bad3r
"""Unit tests for the shared scripts/updater/ helper modules."""

from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path
from typing import TYPE_CHECKING, Any, Self
from urllib.parse import parse_qs, urlsplit

if TYPE_CHECKING:
    from collections.abc import Callable

SOURCE = Path(sys.argv.pop(1) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2])
sys.path.insert(0, str(SOURCE / "scripts"))

from updater import hash as hash_mod  # noqa: E402
from updater import http, nix, platforms, version  # noqa: E402

ZERO_SRI = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
AB_HEX = "ab" * 32
SAMPLE_SRI = "sha256-q6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6s="
SAMPLE_TOKEN = "fixture-auth-value"  # noqa: S105
FAKE_API_URL = "https://api.github.com/repos/owner/repo"


class FakeResponse:
    """Minimal context-managed HTTP response stub for urllib.request.urlopen."""

    def __init__(self, body: bytes, final_url: str) -> None:
        """Store payload bytes and resolved URL."""
        self._buf = io.BytesIO(body)
        self._final_url = final_url

    def __enter__(self) -> Self:
        """Enter context manager."""
        return self

    def __exit__(self, *_args: object) -> None:
        """Exit context manager."""

    def read(self, size: int = -1) -> bytes:
        """Read bytes from payload."""
        return self._buf.read(size)

    def geturl(self) -> str:
        """Return resolved URL after redirects."""
        return self._final_url


class UpdaterLibTest(unittest.TestCase):
    """Exercise http, hash, nix, version, and platforms helpers."""

    def setUp(self) -> None:
        """Create an isolated temporary directory for each test."""
        self.root = Path(tempfile.mkdtemp(prefix="updater-lib-"))
        self.addCleanup(shutil.rmtree, self.root)

    def _expect_eq(self, actual: object, expected: object, label: str) -> None:
        if actual != expected:
            self.fail(f"{label}: expected {expected!r}, got {actual!r}")

    def _expect_true(self, condition: bool, message: str) -> None:  # noqa: FBT001
        if not condition:
            self.fail(message)

    def _expect_raises(
        self,
        exc_type: type[BaseException],
        fn: Callable[[], object],
        label: str,
    ) -> BaseException:
        try:
            fn()
        except exc_type as exc:
            return exc
        except BaseException as exc:  # noqa: BLE001
            self.fail(f"{label}: expected {exc_type.__name__}, got {type(exc).__name__}: {exc}")
        msg = f"{label}: expected {exc_type.__name__} to be raised"
        raise self.failureException(msg)

    def test_http_rejects_non_http_schemes_before_network(self) -> None:
        """fetch_text rejects file, ftp, and data URLs without invoking urlopen."""
        with unittest.mock.patch.object(http.urllib.request, "urlopen") as urlopen:
            for bad_url in ("file:///etc/passwd", "ftp://example.invalid/a", "data:text/plain,hi"):
                self._expect_raises(
                    ValueError,
                    lambda u=bad_url: http.fetch_text(u),
                    f"reject {bad_url}",
                )
            self._expect_eq(urlopen.call_count, 0, "urlopen must not be called")

    def test_http_scopes_github_token_to_exact_host(self) -> None:
        """Authorization header is added only for api.github.com (case-insensitive)."""
        captured: list[tuple[str, str | None, str | None]] = []

        def fake_urlopen(req: Any, timeout: int = 30) -> FakeResponse:  # noqa: ANN401, ARG001
            captured.append(
                (req.full_url, req.get_header("Authorization"), req.get_header("User-agent"))
            )
            return FakeResponse(b"ok", req.full_url)

        with (
            unittest.mock.patch.dict(os.environ, {"GITHUB_TOKEN": SAMPLE_TOKEN}, clear=False),
            unittest.mock.patch.object(http.urllib.request, "urlopen", side_effect=fake_urlopen),
        ):
            http.fetch_text(FAKE_API_URL)
            http.fetch_text("https://API.GITHUB.COM/repos/owner/repo")
            http.fetch_text("https://example.invalid/file")
            http.fetch_text("https://api.github.com.evil.invalid/repos/owner/repo")

        self._expect_eq(captured[0][1], f"token {SAMPLE_TOKEN}", "lowercase api.github.com auth")
        self._expect_eq(captured[0][2], http.DEFAULT_USER_AGENT, "default user-agent")
        self._expect_eq(captured[1][1], f"token {SAMPLE_TOKEN}", "uppercase API.GITHUB.COM auth")
        self._expect_eq(captured[2][1], None, "unrelated host must not receive auth header")
        self._expect_eq(captured[3][1], None, "suffix-spoofed host must not receive auth header")

        captured.clear()
        with (
            unittest.mock.patch.dict(os.environ, {"GITHUB_TOKEN": ""}, clear=False),
            unittest.mock.patch.object(http.urllib.request, "urlopen", side_effect=fake_urlopen),
        ):
            http.fetch_text(FAKE_API_URL)
        self._expect_eq(captured[0][1], None, "empty token must omit auth header")

    def test_http_fetch_json_parses_and_rejects_invalid(self) -> None:
        """fetch_json returns parsed objects/arrays and raises JSONDecodeError on junk."""
        with unittest.mock.patch.object(http, "fetch_text", return_value='{"a": 1}'):
            self._expect_eq(http.fetch_json("https://example.invalid/obj"), {"a": 1}, "json dict")
        with unittest.mock.patch.object(http, "fetch_text", return_value="[1, 2]"):
            self._expect_eq(http.fetch_json("https://example.invalid/arr"), [1, 2], "json list")
        with unittest.mock.patch.object(http, "fetch_text", return_value="{bad"):
            self._expect_raises(
                json.JSONDecodeError,
                lambda: http.fetch_json("https://example.invalid/bad"),
                "invalid json",
            )

    def test_hash_extraction_and_hex_conversion(self) -> None:
        """extract_hash_from_build_error handles all three formats and hex_to_sri matches."""
        for text in (
            f"  got:    {SAMPLE_SRI}\n",
            f"hash mismatch: got {SAMPLE_SRI} wanted {ZERO_SRI}",
            f"actual: {SAMPLE_SRI}",
        ):
            self._expect_eq(hash_mod.extract_hash_from_build_error(text), SAMPLE_SRI, text)
        self._expect_eq(hash_mod.extract_hash_from_build_error("no hash here"), None, "missing")
        self._expect_eq(hash_mod.hex_to_sri("00" * 32), ZERO_SRI, "zero sha256")
        self._expect_eq(hash_mod.hex_to_sri(AB_HEX), SAMPLE_SRI, "ab sha256")
        sha512 = hash_mod.hex_to_sri("00" * 64, algo="sha512")
        self._expect_true(sha512.startswith("sha512-"), f"expected sha512 prefix, got {sha512}")

    def test_hash_url_scheme_and_redirect_guards(self) -> None:
        """Reject non-HTTP(S) sources, redirects, and unpack with headers."""
        self._expect_raises(
            ValueError,
            lambda: hash_mod.calculate_url_hash(
                "https://example.invalid/a.tgz", unpack=True, headers={"X-Test": "1"}
            ),
            "unpack with headers",
        )
        self._expect_raises(
            ValueError,
            lambda: hash_mod.calculate_downloaded_url_hash(
                "file:///etc/passwd", headers={"X-Test": "1"}
            ),
            "file source URL",
        )

        with (
            unittest.mock.patch.object(
                hash_mod.urllib.request,
                "urlopen",
                return_value=FakeResponse(b"secret", "file:///etc/passwd"),
            ),
            unittest.mock.patch.object(hash_mod, "nix_hash_file") as hash_file,
        ):
            self._expect_raises(
                ValueError,
                lambda: hash_mod.calculate_downloaded_url_hash(
                    "https://example.invalid/redirect", headers={"X-Test": "1"}
                ),
                "redirect to file://",
            )
            self._expect_eq(hash_file.call_count, 0, "nix_hash_file must not run on bad redirect")

        seen: dict[str, object] = {}

        def good_urlopen(req: Any, timeout: int = 60) -> FakeResponse:  # noqa: ANN401, ARG001
            seen["header"] = req.get_header("X-custom")
            return FakeResponse(b"payload-bytes", req.full_url)

        def fake_hash(path: Path) -> str:
            seen["content"] = path.read_bytes()
            return SAMPLE_SRI

        with (
            unittest.mock.patch.object(
                hash_mod.urllib.request, "urlopen", side_effect=good_urlopen
            ),
            unittest.mock.patch.object(hash_mod, "nix_hash_file", side_effect=fake_hash),
        ):
            digest = hash_mod.calculate_downloaded_url_hash(
                "https://example.invalid/ok", headers={"X-Custom": "yes"}
            )
        self._expect_eq(digest, SAMPLE_SRI, "downloaded hash")
        self._expect_eq(seen["header"], "yes", "custom header forwarded")
        self._expect_eq(seen["content"], b"payload-bytes", "downloaded bytes hashed")

    def test_nix_command_no_write_lock_file_injection(self) -> None:
        """nix_command injects --no-write-lock-file only on non-mutating flake subcommands."""
        calls: list[list[str]] = []

        def fake_run(cmd: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
            calls.append(cmd)
            return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")

        with unittest.mock.patch.object(nix, "run_command", side_effect=fake_run):
            for sub in ("eval", "build", "run", "develop", "shell"):
                nix.nix_command([sub, ".#x"])
                self._expect_eq(calls[-1][3:5], [sub, "--no-write-lock-file"], sub)
            nix.nix_command(["flake", "metadata", "."])
            self._expect_eq(calls[-1][3:6], ["flake", "metadata", "--no-write-lock-file"], "meta")
            for unchanged in (
                ["flake", "update"],
                ["flake", "lock"],
                ["hash", "file", "a"],
                ["store", "prefetch-file", "https://example.invalid/a"],
                ["eval", "--no-write-lock-file", ".#x"],
            ):
                nix.nix_command(unchanged)
                self._expect_eq(calls[-1][3:], unchanged, f"unchanged {unchanged}")

    def test_nix_run_command_wraps_errors(self) -> None:
        """run_command converts CalledProcessError into NixCommandError with diagnostics."""
        err = subprocess.CalledProcessError(2, ["nix", "eval"], output="out-txt", stderr="err-txt")
        with unittest.mock.patch.object(nix.subprocess, "run", side_effect=err):
            wrapped = self._expect_raises(
                nix.NixCommandError,
                lambda: nix.run_command(["nix", "eval"]),
                "wrap CalledProcessError",
            )
        msg = str(wrapped)
        self._expect_true("Exit code: 2" in msg, f"missing exit code: {msg}")
        self._expect_true("out-txt" in msg and "err-txt" in msg, f"missing output: {msg}")

    def test_version_compare(self) -> None:
        """Semantic comparisons handle multi-digit parts, v-prefix, suffixes, and fallback."""
        self._expect_eq(version.compare_versions("1.10.0", "1.2.0"), 1, "1.10.0 > 1.2.0")
        self._expect_eq(version.compare_versions("1.2", "1.2.0"), 0, "1.2 == 1.2.0")
        self._expect_eq(version.compare_versions("v1.2.3", "1.2.3"), 0, "v prefix ignored")
        self._expect_eq(version.compare_versions("1.0.0", "1.0.0-beta.1"), 1, "release > beta")
        self._expect_eq(version.compare_versions("1.0.0-alpha", "1.0.0-beta"), -1, "alpha < beta")
        self._expect_eq(version.compare_versions("alpha", "beta"), -1, "lexicographic fallback")

    def test_version_github_release_and_tag_pagination(self) -> None:
        """GitHub release/tag helpers strip prefixes, skip prereleases, and paginate."""
        with unittest.mock.patch.object(version, "fetch_json", return_value={"tag_name": "v2.4.1"}):
            self._expect_eq(
                version.fetch_github_latest_release("o", "r"), "2.4.1", "latest release"
            )
        with unittest.mock.patch.object(version, "fetch_json", return_value=[]):
            self._expect_raises(
                TypeError,
                lambda: version.fetch_github_latest_release("o", "r"),
                "non-dict release",
            )

        page1 = [{"name": f"v1.0.{i}"} for i in range(100)]
        page1[0] = {"name": "other-9.9.9"}
        page1[1] = {"name": "v2.0.0-rc1"}
        page2 = [{"name": "v1.2.0"}]
        with unittest.mock.patch.object(version, "fetch_json", side_effect=[page1, page2]) as fetch:
            self._expect_eq(
                version.fetch_github_latest_tag_version("o", "r"),
                "1.2.0",
                "paginated stable tag",
            )
        requests = [urlsplit(call.args[0]) for call in fetch.call_args_list]
        self._expect_eq(
            [(req.hostname, req.path, parse_qs(req.query)) for req in requests],
            [
                ("api.github.com", "/repos/o/r/tags", {"page": [page], "per_page": ["100"]})
                for page in ("1", "2")
            ],
            "requested tag pages",
        )
        with unittest.mock.patch.object(version, "fetch_json", return_value=[{"name": "v1.0-rc1"}]):
            self._expect_raises(
                RuntimeError,
                lambda: version.fetch_github_latest_tag_version("o", "r"),
                "no stable tags",
            )

        mixed_tags = [{"name": "v1.0.0"}, {"name": "v2.0.0-rc1"}]
        with unittest.mock.patch.object(version, "fetch_json", return_value=mixed_tags):
            self._expect_eq(
                version.fetch_github_latest_tag(
                    "o", "r", r"^v(?P<version>\d+\.\d+\.\d+(?:-\w+)?)$"
                ),
                "2.0.0-rc1",
                "explicit prerelease pattern",
            )
        with unittest.mock.patch.object(version, "fetch_json", return_value=mixed_tags):
            self._expect_eq(
                version.fetch_github_latest_tag("o", "r", r"^v(?P<version>[0-9]+(?:\.[0-9]+)*)$"),
                "1.0.0",
                "nested group stable pattern",
            )
        with unittest.mock.patch.object(version, "fetch_json", return_value=[{"name": "other"}]):
            self._expect_raises(
                ValueError,
                lambda: version.fetch_github_latest_tag("o", "r", r"^v(?P<version>\d+\.\d+\.\d+)$"),
                "no matching tag",
            )

    def test_version_text_extract(self) -> None:
        """fetch_version_from_text extracts the version matched by the regex pattern."""
        with unittest.mock.patch.object(version, "fetch_text", return_value="release=4.5.6"):
            self._expect_eq(
                version.fetch_version_from_text("https://example.invalid", r"release=([0-9.]+)"),
                "4.5.6",
                "text extract",
            )

    def test_platforms_calculate_hashes(self) -> None:
        """calculate_platform_hashes formats URL templates for every target platform."""
        seen: dict[str, bool] = {}

        def fake_calc(url: str, *, unpack: bool = False) -> str:
            seen[url] = unpack
            return f"sha256-{url.rsplit('-', 1)[-1]}"

        with unittest.mock.patch.object(platforms, "calculate_url_hash", side_effect=fake_calc):
            result = platforms.calculate_platform_hashes(
                "https://example.invalid/{version}/{platform}",
                {"x86_64-linux": "linux-amd64", "aarch64-darwin": "darwin-arm64"},
                unpack=True,
                version="1.2.3",
            )
        self._expect_eq(
            result,
            {"x86_64-linux": "sha256-amd64", "aarch64-darwin": "sha256-arm64"},
            "platform hashes",
        )
        self._expect_eq(
            seen,
            {
                "https://example.invalid/1.2.3/linux-amd64": True,
                "https://example.invalid/1.2.3/darwin-arm64": True,
            },
            "formatted URLs and unpack flag",
        )


if __name__ == "__main__":
    unittest.main(verbosity=2)
