# Copyright (c) 2026 Bad3r
"""packages/camoucat/update.py against a mocked GitHub release list and PyPI."""

import contextlib
import importlib.util
import io
import json
import shutil
import sys
import tarfile
import tempfile
import unittest
import unittest.mock
from pathlib import Path
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    from types import ModuleType

SOURCE = Path(sys.argv.pop(1) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2])
FILES = [
    "packages/camoucat/update.py",
    "packages/camoucat/default.nix",
    "scripts/updater_bootstrap.py",
]
DIGEST = "ab" * 32
MODEL_URL = "https://github.com/scrapfly/fingerprint-generator/releases/download/m/x.zip"
PINNED = {
    "version": "158.0.1-beta.41",
    "srcHash": "sha256-old",
    "libraryVersion": "0.5.9",
    "libraryHash": "sha256-old",
    "coreVersion": "0.8.0",
    "coreHash": "sha256-old",
    "myuriVersion": "5.1.0",
    "myuriHash": "sha256-old",
    "cursoryVersion": "2.0.0",
    "cursoryHash": "sha256-old",
    "fpgenVersion": "1.3.0",
    "fpgenHash": "sha256-old",
    "modelUrl": MODEL_URL,
    "modelHash": "sha256-old",
}


def release(version: str) -> dict[str, Any]:
    """A GitHub release of the browser with its Linux asset."""
    name = f"camoucat-{version}-lin.x86_64.zip"
    return {
        "tag_name": f"v{version}",
        "draft": False,
        "prerelease": False,
        "assets": [{"name": name, "digest": f"sha256:{DIGEST}"}],
    }


def tarball(name: str, data: dict[str, Any]) -> bytes:
    """An sdist holding one JSON file."""
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as archive:
        raw = json.dumps(data).encode()
        info = tarfile.TarInfo(name)
        info.size = len(raw)
        archive.addfile(info, io.BytesIO(raw))
    return buffer.getvalue()


def sdist_entry(name: str, version: str) -> dict[str, Any]:
    """PyPI's sdist entry for a release."""
    return {
        "packagetype": "sdist",
        "url": f"https://pypi.invalid/{name}/{version}",
        "digests": {"sha256": DIGEST},
    }


class UpdateTest(unittest.TestCase):
    """One updater run per case, in a copy of the checkout's updater files."""

    def setUp(self) -> None:
        """Copy the updater and its library into a fresh checkout with the pinned hashes."""
        self.root = Path(tempfile.mkdtemp(prefix="camoucat-update-"))
        self.addCleanup(shutil.rmtree, self.root)
        (self.root / "flake.nix").write_text("")
        for name in FILES:
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(SOURCE / name, self.root / name)
        shutil.copytree(SOURCE / "scripts/updater", self.root / "scripts/updater")
        self.hashes = self.root / "packages/camoucat/hashes.json"
        self.hashes.write_text(json.dumps(PINNED))
        self.downloads: list[str] = []

    def load(self) -> ModuleType:
        """Import the copied update.py as a fresh module."""
        path = self.root / "packages/camoucat/update.py"
        spec = importlib.util.spec_from_file_location(f"camoucat_update_{id(self)}", path)
        if spec is None or spec.loader is None:
            self.fail("update.py did not load")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def run_update(self, browsers: list[str], launchers: dict[str, tuple[str, str]]) -> str:
        """Run main() with these browser releases and camoucat (browser, camoucore) pairs."""
        module = self.load()
        tarballs = {
            f"https://pypi.invalid/camoucat/{v}": tarball(
                f"camoucat-{v}/camoucat_pin/browser-pin.json", {"tag": f"v{browser}"}
            )
            for v, (browser, _) in launchers.items()
        }
        tarballs |= {
            f"https://pypi.invalid/camoucore/{core}": tarball(
                f"camoucore-{core}/core/src/fpgen-model.json",
                {"url": MODEL_URL, "sha256": DIGEST},
            )
            for _, core in launchers.values()
        }

        def fetch_json(url: str) -> Any:  # noqa: ANN401
            if url.startswith("https://api.github.com/"):
                return [release(v) for v in browsers]
            path = url.removeprefix("https://pypi.org/pypi/").removesuffix("/json")
            name, _, version = path.partition("/")
            if name == "camoucat" and not version:
                return {"releases": {v: [sdist_entry(name, v)] for v in launchers}}
            if name == "camoucat":
                core = launchers[version][1]
                # PKG-INFO's form; camoucore's own pins use the bare one.
                return {"info": {"requires_dist": [f"camoucore (=={core})"]}}
            if name == "camoucore":
                return {
                    "info": {"requires_dist": ["requests", "myuri==5.1.1"]},
                    "urls": [sdist_entry(name, version)],
                }
            if name == "myuri":
                return {"urls": [sdist_entry(name, version)]}
            if name in {"cursory", "fpgen"}:
                return {
                    "releases": {
                        v: [sdist_entry(name, v)] for v in ("1.4.0", "2.1.0", "3.0.0", "2.2.0rc1")
                    }
                }
            raise AssertionError(url)

        def urlopen(url: str, timeout: float) -> io.BytesIO:  # noqa: ARG001
            self.downloads.append(url.removeprefix("https://pypi.invalid/"))
            return io.BytesIO(tarballs[url])

        out = io.StringIO()
        with (
            unittest.mock.patch.object(module, "fetch_json", fetch_json),
            unittest.mock.patch.object(module.urllib.request, "urlopen", urlopen),
            unittest.mock.patch.object(sys, "argv", ["update.py"]),
            contextlib.redirect_stdout(out),
        ):
            module.main()
        return out.getvalue()

    def test_browser_without_a_launcher_yet_keeps_the_browser(self) -> None:
        """A browser no launcher names yet stays out; the pinned browser's launcher still moves."""
        out = self.run_update(
            ["159.0-beta.1"],
            {
                "0.5.11": ("158.0.1-beta.41", "0.8.1"),
                "0.5.10": ("158.0.1-beta.41", "0.8.0"),
                "0.5.8": ("157", "0.7.0"),
            },
        )
        self.assertIn("No camoucat launcher on PyPI pairs with browser 159.0-beta.1 yet", out)
        pins = json.loads(self.hashes.read_text())
        self.assertEqual(
            (pins["version"], pins["srcHash"], pins["libraryVersion"], pins["coreVersion"]),
            ("158.0.1-beta.41", "sha256-old", "0.5.11", "0.8.1"),
        )
        self.assertEqual(self.downloads, ["camoucat/0.5.11", "camoucat/0.5.10", "camoucore/0.8.1"])

    def test_paired_launcher_moves_every_pin(self) -> None:
        """The newest camoucat naming the browser is taken with the camoucore it pins."""
        out = self.run_update(
            ["159.0-beta.1"],
            {"0.6.0": ("159.0-beta.1", "0.9.0"), "0.5.10": ("158.0.1-beta.41", "0.8.0")},
        )
        self.assertIn("Updated", out)
        pins = json.loads(self.hashes.read_text())
        self.assertEqual(
            (
                pins["version"],
                pins["libraryVersion"],
                pins["coreVersion"],
                pins["myuriVersion"],
                pins["cursoryVersion"],
                pins["fpgenVersion"],
            ),
            ("159.0-beta.1", "0.6.0", "0.9.0", "5.1.1", "2.1.0", "1.4.0"),
        )
        self.assertEqual(self.downloads, ["camoucat/0.6.0", "camoucore/0.9.0"])

    def test_launcher_release_for_the_same_browser_moves_the_launcher_pins(self) -> None:
        """A camoucat release for the pinned browser moves camoucat and camoucore."""
        out = self.run_update(
            ["158.0.1-beta.41"],
            {"0.5.10": ("158.0.1-beta.41", "0.8.1"), "0.5.9": ("158.0.1-beta.41", "0.8.0")},
        )
        self.assertIn("Updated", out)
        pins = json.loads(self.hashes.read_text())
        self.assertEqual(
            (pins["version"], pins["libraryVersion"], pins["coreVersion"]),
            ("158.0.1-beta.41", "0.5.10", "0.8.1"),
        )
        self.assertEqual(self.downloads, ["camoucat/0.5.10", "camoucore/0.8.1"])

    def test_skips_deleted_wheel_only_and_yanked_releases(self) -> None:
        """Deleted, wheel-only, and yanked PyPI releases are skipped without downloading them."""
        module = self.load()
        downloads: list[str] = []

        def fake_pypi(name: str, _version: str | None = None) -> dict[str, Any]:
            if name == "camoucat":
                return {
                    "releases": {
                        "0.6.3": [],
                        "0.6.2": [{"packagetype": "bdist_wheel", "url": "https://pypi.invalid/w"}],
                        "0.6.1": [{**sdist_entry(name, "0.6.1"), "yanked": True}],
                        "0.6.0": [{**sdist_entry(name, "0.6.0"), "yanked": False}],
                    }
                }
            if name == "cursory":
                return {
                    "releases": {
                        "2.3.0": [],
                        "2.2.0": [{**sdist_entry(name, "2.2.0"), "yanked": True}],
                        "2.1.0": [{**sdist_entry(name, "2.1.0"), "yanked": False}],
                    }
                }
            if name == "fpgen":
                return {
                    "releases": {
                        "1.5.0": [{"packagetype": "bdist_wheel", "url": "https://pypi.invalid/w"}],
                        "1.4.0": [{**sdist_entry(name, "1.4.0"), "yanked": False}],
                    }
                }
            raise AssertionError(name)

        def fake_member_json(url: str, _name: str) -> dict[str, Any]:
            downloads.append(url)
            return {"tag": "v159.0-beta.1"}

        with (
            unittest.mock.patch.object(module, "pypi", fake_pypi),
            unittest.mock.patch.object(module, "_member_json", fake_member_json),
        ):
            self.assertEqual(
                module.paired_library(["159.0-beta.1"], "0.5.9"),
                ("159.0-beta.1", "0.6.0", DIGEST),
            )
            self.assertEqual(module.newest_below("cursory", (3,)), ("2.1.0", DIGEST))
            self.assertEqual(module.newest_below("fpgen", (2,)), ("1.4.0", DIGEST))
        self.assertEqual(downloads, ["https://pypi.invalid/camoucat/0.6.0"])

    def test_pinned_release_still_pairs_after_a_yank(self) -> None:
        """A yank of the camoucat pinned now does not stop the update."""
        module = self.load()
        releases = {"0.6.0": [{**sdist_entry("camoucat", "0.6.0"), "yanked": True}]}
        with (
            unittest.mock.patch.object(module, "pypi", return_value={"releases": releases}),
            unittest.mock.patch.object(module, "_member_json", return_value={"tag": "v159.0"}),
        ):
            self.assertEqual(module.paired_library(["159.0"], "0.6.0"), ("159.0", "0.6.0", DIGEST))
            self.assertIsNone(module.paired_library(["159.0"], "0.5.9"))

    def test_exact_dependency_can_still_use_its_only_sdist_after_a_yank(self) -> None:
        """A dependency pinned by upstream can still resolve its exact source archive."""
        module = self.load()
        source = {**sdist_entry("camoucore", "0.8.0"), "yanked": True}
        with unittest.mock.patch.object(module, "pypi", return_value={"urls": [source]}):
            _, entry = module.pinned_release("camoucore", "0.8.0")
        self.assertEqual(entry, source)

    def test_newest_below_raises_when_no_installable_sdist_exists(self) -> None:
        """newest_below raises a clear RuntimeError when every candidate lacks a usable sdist."""
        module = self.load()
        fake_data = {
            "releases": {
                "1.1.0": [],
                "1.0.0": [{**sdist_entry("fpgen", "1.0.0"), "yanked": True}],
            }
        }
        with (
            unittest.mock.patch.object(module, "pypi", return_value=fake_data),
            self.assertRaisesRegex(RuntimeError, "No stable fpgen release"),
        ):
            module.newest_below("fpgen", (2,))


if __name__ == "__main__":
    unittest.main()
