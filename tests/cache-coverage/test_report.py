# Copyright (c) 2026 Bad3r
# ruff: noqa: PT009 -- unittest also checks these assertions under python -O.
"""Exercise the cache verdict with fake evaluations and narinfo responses."""

import json
import os
import subprocess
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

REPORT = Path(__file__).resolve().parents[2] / "scripts/cache-coverage.sh"
ENV_ERROR = 2
NIX = """#!/bin/sh
shift 2
case "$1 $2" in
    'path-info --derivation') echo /nix/store/local-widget.drv ;;
    'derivation show') cat "$FIXTURE/graph.json" ;;
    'eval --json')
        case "$3" in
            --expr) cat "$FIXTURE/stock.json" ;;
            *) cat "$FIXTURE/substituters.json" ;;
        esac ;;
    *) exit 98 ;;
esac
"""
CURL = """#!/bin/sh
case "$1" in
    --parallel)
        for cfg do :; done
        sed -n 's/^url = "\\(.*\\)"$/\\1/p' "$cfg" |
        while IFS= read -r url; do
            case "$url" in
                https://cache.example.invalid/stock.narinfo) echo "200 $url" ;;
                *) echo "404 $url" ;;
            esac
        done ;;
    *)
        [ "$NAR_SIZE" != offline ] || exit 28
        while [ "$1" != --output ]; do shift; done
        printf 'NarSize: %s\\n' "$NAR_SIZE" > "$2" ;;
esac
"""


class CoverageReport(unittest.TestCase):
    """Run one unserved local derivation with a served stock counterpart."""

    def setUp(self) -> None:
        """Supply the complete graph and all external command responses."""
        self.fixture = Path(self.enterContext(TemporaryDirectory()))
        for name, script in {"nix": NIX, "curl": CURL, "git": "#!/bin/sh\nexit 1\n"}.items():
            path = self.fixture / name
            path.write_text(script)
            path.chmod(0o755)
        (self.fixture / "flake.nix").touch()
        (self.fixture / "substituters.json").write_text('["https://cache.example.invalid"]')
        locked = {"type": "github", "owner": "owner", "repo": "repo", "rev": "abc", "narHash": "x"}
        nodes = {"root": {"inputs": {"nixpkgs": "np"}}, "np": {"locked": locked}}
        (self.fixture / "flake.lock").write_text(json.dumps({"nodes": nodes}))
        drv = {
            "name": "widget-1",
            "env": {"pname": "widget", "version": "1"},
            "outputs": {"out": {"path": "/nix/store/local-widget"}},
            "system": "x86_64-linux",
        }
        (self.fixture / "graph.json").write_text(
            json.dumps({"derivations": {"local-widget.drv": drv}})
        )
        stock = {"widget": {"p": "/nix/store/stock-widget", "v": "1", "m": "widget-1"}}
        (self.fixture / "stock.json").write_text(json.dumps(stock))

    def _report(self, size: str, *extra: str, count: str = "1") -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [
                REPORT,
                "--flake-dir",
                self.fixture,
                "--host",
                "test",
                "--max-count",
                count,
                "--max-size",
                "1K",
                *extra,
            ],
            env={
                **os.environ,
                "PATH": f"{self.fixture}:{os.environ['PATH']}",
                "FIXTURE": str(self.fixture),
                "ALLOW_DIRTY": "false",
                "NAR_SIZE": size,
            },
            capture_output=True,
            text=True,
            check=False,
            timeout=10,
        )

    def test_size_threshold(self) -> None:
        """Only a measured size within the inclusive budget can pass."""
        for size, expected in (("1024", 0), ("1025", 1), ("", 2), ("bad", 2), ("offline", 2)):
            with self.subTest(size=size):
                result = self._report(size)
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                if expected == ENV_ERROR:
                    self.assertNotIn("result: OK", result.stdout)
                    self.assertIn("NarSize", result.stderr)

    def test_unknown_size_keeps_the_report(self) -> None:
        """The entry is still printed, and a count over the threshold already fails."""
        result = self._report("offline")
        self.assertIn("unexpected-local (1)", result.stdout)
        self.assertEqual(self._report("offline", count="0").returncode, 1)

    def test_nix_failure_is_an_environment_error(self) -> None:
        """Neither Nix call may exit with the code of a coverage failure."""
        for name in ("graph.json", "stock.json"):
            with self.subTest(name=name):
                file = self.fixture / name
                content = file.read_text()
                file.unlink()
                self.assertEqual(self._report("1024").returncode, ENV_ERROR)
                file.write_text(content)

    def test_allowlisted_size_excluded(self) -> None:
        """Allowlisted entries consume none of the size budget."""
        allowlist = self.fixture / "allowlist"
        allowlist.write_text("widget\n")
        result = self._report("offline", "--allowlist", str(allowlist))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("allowlisted (1)", result.stdout)

    def test_substituter_eval_failure(self) -> None:
        """The default cache alone cannot decide what the host can substitute."""
        (self.fixture / "substituters.json").unlink()
        result = self._report("1025")
        self.assertEqual(result.returncode, ENV_ERROR, result.stdout + result.stderr)
        self.assertNotIn("result: OK", result.stdout)
        self.assertIn("cannot read substituters for test", result.stderr)
        (self.fixture / "substituters.json").write_text("[]")
        result = self._report("1025")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("diverged-uncached (1)", result.stdout)


if __name__ == "__main__":
    unittest.main()
