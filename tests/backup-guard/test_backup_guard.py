# Copyright (c) 2026 Bad3r

"""Property tests for the backup-guard PreToolUse hook."""

from __future__ import annotations

import importlib.util
import json
import shutil
import string
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import TYPE_CHECKING

from hypothesis import given, settings
from hypothesis import strategies as st

if TYPE_CHECKING:
    from types import ModuleType

SUBJECT = Path(sys.argv.pop(1) if len(sys.argv) > 1 else "modules/agents/hooks/backup-guard.py")
SCRATCH = "/data/agents"
SESSION = "0123abcd-0000-4000-8000-000000000000"
TMP = f"{SCRATCH}/sessions/{SESSION}"


def load(name: str, scratch: str) -> ModuleType:
    """Import the hook as a module with a scratch root as its argument."""
    saved = sys.argv
    sys.argv = [str(SUBJECT), scratch]
    try:
        spec = importlib.util.spec_from_file_location(name, SUBJECT)
        if spec is None or spec.loader is None:
            raise ImportError(SUBJECT)
        module = importlib.util.module_from_spec(spec)
        sys.modules[name] = module
        spec.loader.exec_module(module)
    finally:
        sys.argv = saved
    return module


GUARD = load("backup_guard", SCRATCH)
# Temp dirs may sit in the real session dir, which GUARD allows; this copy
# treats only a scratch root that does not exist as allowed.
DISK_GUARD = load("backup_guard_disk", "/nonexistent-scratch")


def disk_root() -> str:
    """A fresh directory outside every root DISK_GUARD allows."""
    parent = Path(tempfile.gettempdir())
    if DISK_GUARD.allowed(str(parent)):
        parent = Path.cwd()
    return tempfile.mkdtemp(dir=parent)


names = st.text(string.ascii_lowercase + string.digits, min_size=1, max_size=12)
extensions = st.sampled_from(["", ".nix", ".json", ".py", ".md"])
markers = st.sampled_from(["bak", "orig", "old", "backup", "pre-edit", "20261210"])
separators = st.sampled_from([".", "-", "_"])
read_only_branch = st.sampled_from(
    ["", "-a", "-r", "-vv", "--show-current", "--list", "-r --contains HEAD", "-d x", "-m a b"]
)


def bash(command: str, cwd: str = "/repo") -> dict[str, object]:
    """A Claude Code Bash payload."""
    return {
        "tool_name": "Bash",
        "cwd": cwd,
        "session_id": SESSION,
        "tool_input": {"command": command},
    }


def denied(payload: dict[str, object], guard: ModuleType = GUARD) -> bool:
    """Tell whether the hook denies a payload."""
    return guard.evaluate(payload) is not None


class BackupGuardProperties(unittest.TestCase):
    """Properties that hold for every input, not only the registry cases."""

    @settings(max_examples=300, deadline=None)
    @given(st.text(max_size=200))
    def test_never_raises(self, command: str) -> None:
        """Arbitrary command text yields a decision, never an exception."""
        result = GUARD.evaluate(bash(command))
        self.assertTrue(result is None or isinstance(result, str))

    @settings(max_examples=200, deadline=None)
    @given(names, extensions, separators, markers)
    def test_decorated_copy_denied_outside(
        self, name: str, extension: str, separator: str, marker: str
    ) -> None:
        """A copy named after its source plus a backup marker is denied."""
        source = name + extension
        self.assertTrue(denied(bash(f"cp {source} {source}{separator}{marker}")))

    @settings(max_examples=200, deadline=None)
    @given(names, extensions, separators, markers)
    def test_session_dir_always_allowed(
        self, name: str, extension: str, separator: str, marker: str
    ) -> None:
        """The same copy into the session dir or via $TMPDIR passes."""
        source = name + extension
        target = f"{source}{separator}{marker}"
        self.assertFalse(denied(bash(f"cp {source} {TMP}/{target}")))
        self.assertFalse(denied(bash(f"cp {source} $TMPDIR/{target}")))
        self.assertFalse(denied(bash(f"cp {source} {target}", cwd=TMP)))

    @settings(max_examples=100, deadline=None)
    @given(names, extensions, markers)
    def test_quoting_does_not_change_the_decision(
        self, name: str, extension: str, marker: str
    ) -> None:
        """Quoted, unquoted and brace spellings of a copy get the same decision."""
        source = name + extension
        plain = denied(bash(f"cp {source} {source}.{marker}"))
        self.assertEqual(plain, denied(bash(f"cp '{source}' \"{source}.{marker}\"")))
        self.assertEqual(plain, denied(bash(f"cp {source}{{,.{marker}}}")))

    @settings(max_examples=100, deadline=None)
    @given(read_only_branch)
    def test_read_only_branch_forms_pass(self, options: str) -> None:
        """Listing, deleting and renaming branches is never a backup."""
        self.assertFalse(denied(bash(f"git branch {options}".strip())))

    @settings(max_examples=100, deadline=None)
    @given(names, markers)
    def test_quoted_text_is_not_a_command(self, name: str, marker: str) -> None:
        """A backup command inside a string or heredoc body is not run."""
        self.assertFalse(denied(bash(f"echo 'cp {name} {name}.{marker}'")))
        self.assertFalse(denied(bash(f"cat <<'EOF'\ncp {name} {name}.{marker}\nEOF")))

    def test_sibling_rule_needs_the_sibling(self) -> None:
        """A backup-word directory is denied only beside the name it decorates."""
        root = disk_root()
        self.addCleanup(shutil.rmtree, root)
        self.assertFalse(denied(bash("mkdir antigravity-backup", cwd=root), DISK_GUARD))
        Path(root, "antigravity").mkdir()
        self.assertTrue(denied(bash("mkdir antigravity-backup", cwd=root), DISK_GUARD))
        # A file of its own type beside a directory of the bare name is no copy.
        Path(root, "restic").mkdir()
        self.assertFalse(denied(bash("touch restic-backup.nix", cwd=root), DISK_GUARD))

    def test_existing_directory_destination(self) -> None:
        """A copy into an existing directory is judged by that directory's name."""
        root = disk_root()
        self.addCleanup(shutil.rmtree, root)
        Path(root, "snapshot").mkdir()
        self.assertTrue(denied(bash("cp a.nix snapshot", cwd=root), DISK_GUARD))
        Path(root, "dest").mkdir()
        self.assertFalse(denied(bash("cp a.nix dest", cwd=root), DISK_GUARD))

    def test_repository_dirs_are_not_snapshot_dirs(self) -> None:
        """In a repo only a new plain snapshot dir holds copies; elsewhere a backup word does."""
        root = disk_root()
        self.addCleanup(shutil.rmtree, root)
        aside = "cp a/x.mjs e/core-before/x.mjs"
        self.assertTrue(denied(bash(aside, cwd=root), DISK_GUARD))
        Path(root, ".git").mkdir()
        Path(root, ".git", "HEAD").write_text("ref: refs/heads/main\n")
        self.assertFalse(denied(bash(aside, cwd=root), DISK_GUARD))
        command = "mkdir -p tests/backup-guard && cp tests/scratch-guard/run.sh tests/backup-guard/"
        self.assertFalse(denied(bash(command, cwd=root), DISK_GUARD))
        self.assertTrue(denied(bash("mkdir backups && cp config backups", cwd=root), DISK_GUARD))
        Path(root, "backups").mkdir()
        # An existing backups/ in a repo is part of the project.
        self.assertFalse(denied(bash("cp config backups/config", cwd=root), DISK_GUARD))
        self.assertFalse(
            denied(bash("mkdir -p backups && cp config backups/", cwd=root), DISK_GUARD)
        )
        self.assertFalse(
            denied(bash("mkdir -p backups/new && cp config backups/config", cwd=root), DISK_GUARD)
        )
        Path(root, "src", "snapshots").mkdir(parents=True)
        self.assertFalse(denied(bash("cp new.snap src/snapshots/new.snap", cwd=root), DISK_GUARD))
        self.assertFalse(denied(bash("cp tsconfig.json backup-cli/", cwd=root), DISK_GUARD))

    def test_linked_worktree_refs_follow_the_main_repo(self) -> None:
        """A worktree in scratch whose refs live in an outside repo gets the branch rule."""
        root = disk_root()
        self.addCleanup(shutil.rmtree, root)
        guard = load("backup_guard_linked", f"{root}/scratch")
        main = Path(root, "main", ".git")
        Path(main, "worktrees", "wt").mkdir(parents=True)
        Path(main, "HEAD").write_text("ref: refs/heads/main\n")
        Path(main, "worktrees", "wt", "commondir").write_text("../..\n")
        sessions = Path(root, "scratch", "sessions", SESSION)
        linked = Path(sessions, "wt")
        linked.mkdir(parents=True)
        Path(linked, ".git").write_text(f"gitdir: {main}/worktrees/wt\n")
        self.assertTrue(denied(bash("git branch snapshot", cwd=str(linked)), guard))
        clone = Path(sessions, "clone")
        Path(clone, ".git").mkdir(parents=True)
        self.assertFalse(denied(bash("git branch snapshot", cwd=str(clone)), guard))
        # A push lands in the receiving repo's refs; an empty .git above scratch is no repo.
        Path(root, "scratch", ".git").mkdir()
        push = "git push {} HEAD:refs/heads/backup/x"
        self.assertTrue(denied(bash(push.format(linked)), guard))
        self.assertFalse(denied(bash(push.format(Path(sessions, "plain.git"))), guard))

    def test_hostile_payloads_pass(self) -> None:
        """Malformed or unencodable payloads yield no decision rather than a crash."""
        self.assertIsNone(GUARD.evaluate({"tool_name": [], "tool_input": {"command": "ls"}}))
        self.assertIsNone(GUARD.evaluate(bash("cat " + chr(0xD800))))
        self.assertIsNone(GUARD.evaluate(bash("true && " * 2000 + "touch out")))
        self.assertIsNone(GUARD.evaluate(bash("mkdir -p //tmp/build")))
        nested = "for i in 1; do cd /repo/x; " * 40 + "touch out" + "; done" * 40
        self.assertIsNone(GUARD.evaluate(bash(nested)))

    def test_process_output(self) -> None:
        """The script prints Claude and Antigravity deny shapes, and nothing on a pass."""
        claude = json.dumps(bash("cp a.nix a.nix.bak"))
        agy = json.dumps(
            {
                "conversationId": SESSION,
                "cwd": "/repo",
                "toolCall": {"name": "run_command", "args": {"CommandLine": "cp a a.bak"}},
            }
        )
        for payload, key in ((claude, "hookSpecificOutput"), (agy, "decision")):
            result = subprocess.run(
                [sys.executable, "-I", str(SUBJECT), SCRATCH],
                input=payload,
                capture_output=True,
                text=True,
                check=True,
            )
            self.assertIn(key, json.loads(result.stdout))
            self.assertEqual(result.stderr, "")
        quiet = subprocess.run(
            [sys.executable, "-I", str(SUBJECT), SCRATCH],
            input=json.dumps(bash("ls")),
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertEqual(quiet.stdout, "")

    def test_backup_advice_preserves_staged_changes(self) -> None:
        """An index entry can differ from both HEAD and the working file."""
        reason = GUARD.evaluate(bash("git branch snapshot"))
        self.assertIn("`git diff --cached --binary --no-textconv --no-ext-diff`", reason)
        self.assertIn("`git diff --binary --no-textconv --no-ext-diff`", reason)
        self.assertIn("separate", reason)
        copy_reason = GUARD.evaluate(bash("cp config config.bak"))
        self.assertIn("uncommitted", copy_reason)

    def test_editor_filenames_after_double_dash(self) -> None:
        """An editor can read a file literally named -i.bak."""
        for command in ("sed -n -e p", "perl -ne 'print'"):
            with self.subTest(command=command):
                self.assertFalse(denied(bash(f"{command} -- -i.bak record.txt")))
                self.assertTrue(denied(bash(f"{command} -i.bak -- -input")))

    def test_double_quoted_line_continuation(self) -> None:
        """Wrapping a quoted scratch path across source lines preserves the path."""
        wrapped = TMP.replace("sessions", "ses\\\nsions")
        self.assertFalse(denied(bash(f'cp report "{wrapped}/report.bak"')))
        literal = TMP.replace("sessions", "ses\nsions")
        self.assertTrue(denied(bash(f'cp report "{literal}/report.bak"')))


if __name__ == "__main__":
    unittest.main()
