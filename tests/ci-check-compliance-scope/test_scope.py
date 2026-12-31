# Copyright (c) 2026 Bad3r
"""Tests for .github/scripts/check-compliance-scope.py."""

from __future__ import annotations

import importlib.util
import io
import json
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from typing import TYPE_CHECKING, Any
from unittest.mock import patch

if TYPE_CHECKING:
    from types import ModuleType


def _load_scope_module(repo_root: Path) -> ModuleType:
    """Import .github/scripts/check-compliance-scope.py from repo_root."""
    script_path = repo_root / ".github" / "scripts" / "check-compliance-scope.py"
    spec = importlib.util.spec_from_file_location("check_compliance_scope", script_path)
    if spec is None or spec.loader is None:
        msg = f"could not load {script_path}"
        raise RuntimeError(msg)
    module = importlib.util.module_from_spec(spec)
    sys.modules["check_compliance_scope"] = module
    spec.loader.exec_module(module)
    return module


REPO_ROOT = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2]
scope = _load_scope_module(REPO_ROOT)


def _git(repo: Path, *args: str) -> str:
    """Run git in repo and return stdout."""
    proc = subprocess.run(
        ["git", *args],
        cwd=repo,
        check=True,
        capture_output=True,
        text=True,
    )
    return proc.stdout.strip()


def _make_checks_data(*extra: str) -> dict[str, Any]:
    """Build runtimeChecks covering all mapped rule keys plus any extra names."""
    names = [*scope.RUNTIME_CHECK_RULES, *extra]
    return {
        "allNames": names,
        "checks": {name: f"/nix/store/{name}.drv" for name in names},
        "runtimeChecks": {name: f"/nix/store/{name}.drv^out" for name in names},
    }


class TestPlanScope(unittest.TestCase):
    """Test path classification into skip, targeted, scoped, and full modes."""

    def test_empty_diff_skips(self) -> None:
        """An empty change list skips Nix setup and checks."""
        plan = scope.plan_scope([])
        self.assertEqual(plan["mode"], "skip")
        self.assertEqual(plan["changed_files"], [])
        self.assertEqual(plan["targeted_checks"], [])

    def test_inert_docs_and_unrelated_workflows_skip(self) -> None:
        """Pure docs, review eval cases and unrelated workflow edits skip compliance eval."""
        plan = scope.plan_scope(
            [
                ".claude/code-review/eval/cases.yaml",
                "docs/apps/foo.md",
                "README.md",
                "AGENTS.md",
                "scripts/README.md",
                "tests/README.md",
                ".github/ISSUE_TEMPLATE/bug.yml",
                ".github/workflows/ocr-review.yml",
            ]
        )
        self.assertEqual(plan["mode"], "skip")
        self.assertEqual(plan["targeted_checks"], [])

    def test_banned_phrases_is_targeted(self) -> None:
        """Editing banned-phrases.txt targets docs-style suites without full eval."""
        plan = scope.plan_scope(["docs/technical-writing/banned-phrases.txt"])
        self.assertEqual(plan["mode"], "targeted")
        self.assertEqual(
            plan["targeted_checks"],
            ["script-tests-docs-style", "script-tests-docs-style-wrapper-inputs"],
        )

    def test_test_only_pr_is_targeted(self) -> None:
        """Test-only changes run only the matching script-tests checks."""
        plan = scope.plan_scope(
            [
                "tests/docs-style/run.sh",
                "tests/ci-check-compliance-scope/test_scope.py",
            ]
        )
        self.assertEqual(plan["mode"], "targeted")
        self.assertEqual(
            plan["targeted_checks"],
            [
                "build-time-shell",
                "script-tests-ci-check-compliance-scope",
                "script-tests-docs-style",
                "script-tests-docs-style-wrapper-inputs",
                "shellcheck-tree",
            ],
        )

    def test_agent_template_markdown_is_never_skipped(self) -> None:
        """Markdown under modules/ is a Nix input and must trigger scoped eval."""
        changed = "modules/agents/antigravity-cli/templates/builtin_agents/foo.md"
        plan = scope.plan_scope([changed])
        self.assertEqual(plan["mode"], "scoped")
        checks_data = _make_checks_data()
        selected = set(scope.select_installables(plan, checks_data))
        expected = {
            checks_data["runtimeChecks"]["antigravity-cli/activation-merge"],
            checks_data["runtimeChecks"]["antigravity-cli/binary-patches"],
        }
        self.assertLessEqual(expected, selected)
        self.assertNotIn(checks_data["runtimeChecks"]["apps/browser-fetch"], selected)

    def test_global_triggers_force_full(self) -> None:
        """Flake, workflow, and scope-script edits force full mode."""
        for trigger in (
            "flake.lock",
            "flake.nix",
            ".github/workflows/check.yml",
            ".github/check-compliance.nix",
            ".github/actions/install-nix/substituters.conf",
            ".github/scripts/check-compliance-scope.py",
        ):
            with self.subTest(trigger=trigger):
                plan = scope.plan_scope([trigger])
                self.assertEqual(plan["mode"], "full")

    def test_cache_push_workflow_is_not_inert(self) -> None:
        """cache-push.yml edits stay in scoped eval instead of skipping."""
        plan = scope.plan_scope([".github/workflows/cache-push.yml"])
        self.assertEqual(plan["mode"], "scoped")

    def test_unrelated_app_edit_runs_zero_runtime_checks(self) -> None:
        """Editing an app without runtime checks evaluates in scoped mode with zero builds."""
        plan = scope.plan_scope(["modules/apps/wine-tools.nix"])
        self.assertEqual(plan["mode"], "scoped")
        checks_data = _make_checks_data()
        selected = scope.select_installables(plan, checks_data)
        self.assertEqual(selected, [])

    def test_cross_package_coupling_and_gitignore(self) -> None:
        """Shared package and .gitignore edits select dependent checks."""
        checks_data = _make_checks_data()
        bf_plan = scope.plan_scope(["packages/browser-fetch/browser_fetch/cli.py"])
        bf_selected = scope.select_installables(bf_plan, checks_data)
        self.assertEqual(
            bf_selected,
            [
                checks_data["runtimeChecks"]["apps/browser-fetch"],
                checks_data["runtimeChecks"]["apps/kagi-search"],
            ],
        )

        gi_plan = scope.plan_scope([".gitignore"])
        gi_selected = scope.select_installables(gi_plan, checks_data)
        self.assertEqual(
            gi_selected,
            [checks_data["runtimeChecks"]["script-tests-secrets-guard-gitignore-contract"]],
        )

    def test_secrets_guard_suite_and_unknown_suite_targeting(self) -> None:
        """Suite targeting derives from rules and unknown suites fall back to scoped."""
        sg_plan = scope.plan_scope(["tests/secrets-guard/run.sh"])
        self.assertEqual(sg_plan["mode"], "targeted")
        self.assertEqual(
            sg_plan["targeted_checks"],
            ["build-time-shell", "script-tests-secrets-guard", "shellcheck-tree"],
        )

        unknown_plan = scope.plan_scope(["tests/unknown-suite/run.sh"])
        self.assertEqual(unknown_plan["mode"], "scoped")

    def test_targeted_shell_change_adds_build_time_shell(self) -> None:
        """A mapped tests/ shell file stays targeted and also builds build-time-shell."""
        plan = scope.plan_scope(["docs/apps/foo.md", "tests/prune-old-stashes/run.sh"])
        self.assertEqual(plan["mode"], "targeted")
        self.assertEqual(
            plan["targeted_checks"],
            [
                "build-time-shell",
                "script-tests-prune-old-stashes",
                "script-tests-prune-old-stashes-wrapper-inputs",
                "shellcheck-tree",
            ],
        )
        self.assertIn(
            'path:.#checks.x86_64-linux."build-time-shell"',
            scope.select_installables(plan, None),
        )

    def test_targeted_change_without_test_shell_omits_build_time_shell(self) -> None:
        """Targeted paths that build-time-shell does not scan leave it out."""
        for changed in (
            "tests/ci-check-compliance-scope/test_scope.py",
            ".github/scripts/upstream-tracker.sh",
        ):
            with self.subTest(changed=changed):
                plan = scope.plan_scope([changed])
                self.assertEqual(plan["mode"], "targeted")
                self.assertNotIn("build-time-shell", plan["targeted_checks"])

    def test_targeted_shell_change_adds_shellcheck_tree(self) -> None:
        """Any targeted .sh file builds shellcheck-tree, also outside tests/."""
        for changed, expected in (
            (".github/scripts/upstream-tracker.sh", True),
            ("docs/hardware/keyboards/fc660c/firmware/flash-fc660c.sh", True),
            ("tests/secrets-guard/run.sh", True),
            ("tests/ci-check-compliance-scope/test_scope.py", False),
        ):
            with self.subTest(changed=changed):
                plan = scope.plan_scope([changed])
                self.assertEqual(plan["mode"], "targeted")
                self.assertEqual("shellcheck-tree" in plan["targeted_checks"], expected)

    def test_build_time_shell_does_not_cover_unmapped_suite(self) -> None:
        """An unmapped suite stays scoped, alone or beside a mapped one."""
        for changed in (
            ["tests/new-suite/run.sh"],
            ["tests/new-suite/run.sh", "tests/prune-old-stashes/run.sh"],
        ):
            with self.subTest(changed=changed):
                plan = scope.plan_scope(changed)
                self.assertEqual(plan["mode"], "scoped")
                self.assertEqual(plan["targeted_checks"], [])

    def test_scoped_change_selects_build_time_shell(self) -> None:
        """Scoped PRs confined to one scanned tree still build build-time-shell."""
        checks_data = _make_checks_data("build-time-shell")
        for changed in (
            "modules/apps/wine-tools.nix",
            "packages/rip/default.nix",
            "scripts/prune-old-stashes.sh",
            "tests/new-suite/run.sh",
        ):
            with self.subTest(changed=changed), redirect_stderr(io.StringIO()):
                plan = scope.plan_scope([changed])
                self.assertEqual(plan["mode"], "scoped")
                self.assertIn(
                    checks_data["runtimeChecks"]["build-time-shell"],
                    scope.select_installables(plan, checks_data),
                )

    def test_upstream_tracker_markdown_fixture_is_targeted(self) -> None:
        """Markdown fixtures inside a test suite route to that suite instead of skipping."""
        plan = scope.plan_scope(["tests/ci-upstream-tracker/fixtures/01-simple-blocker-pr.md"])
        self.assertEqual(plan["mode"], "targeted")
        self.assertEqual(plan["targeted_checks"], ["script-tests-ci-upstream-tracker"])

    def test_nested_scripts_markdown_is_not_skipped(self) -> None:
        """Only top-level scripts/*.md files are treated as inert."""
        plan = scope.plan_scope(["scripts/subdir/notes.md"])
        self.assertEqual(plan["mode"], "scoped")

    def test_shared_dependency_rules_cover_review_regressions(self) -> None:
        """Checks select when shared scripts, MCP definitions, wrappers, or font modules change."""
        cases = (
            ("modules/agents/hooks/round-report.py", ["agents/hooks/round-report"]),
            (
                "modules/agents/_plugin-options.nix",
                ["codex/browser-cache", "codex/config", "codex/no-openai-telemetry"],
            ),
            (
                "modules/agents/mcp/servers.nix",
                ["codex/browser-cache", "codex/config", "codex/no-openai-telemetry"],
            ),
            (
                "modules/agents/_harness-tmp.nix",
                [
                    "antigravity-cli/prompt-templates",
                    "antigravity-cli/proxy-overrides",
                    "claude-code/launcher-env",
                    "claude-code/wrapper-target-contract",
                    "codex/browser-cache",
                    "codex/config",
                    "script-tests-agents-scratch-sweep",
                ],
            ),
            (
                "modules/agents/_session-tmpdir.nix",
                [
                    "antigravity-cli/proxy-overrides",
                    "antigravity-cli/shell-wrapper",
                    "antigravity-cli/shell-wrapper-atuin",
                    "claude-code/launcher-env",
                    "claude-code/wrapper-target-contract",
                    "codex/config",
                ],
            ),
            (
                "modules/agents/scratch-dir.nix",
                [
                    "agents/hooks/backup-guard",
                    "agents/hooks/round-report",
                    "agents/hooks/scratch-guard",
                    "antigravity-cli/shell-wrapper",
                    "claude-code/launcher-env",
                    "claude-code/wrapper-target-contract",
                ],
            ),
            ("modules/apps/kitty/home.nix", ["shell/zsh-startup"]),
            ("modules/apps/lazygit/home.nix", ["shell/zsh-startup"]),
            (
                "packages/cp-progress/cp-progress.py",
                ["script-tests-cp-progress", "shell/zsh-startup"],
            ),
            ("modules/lib/fonts.nix", ["font-packages"]),
            ("modules/hosts/common/fonts.nix", ["font-packages"]),
            ("modules/hosts/common/office-fonts.nix", ["font-packages"]),
            (
                "modules/agents/_rm-shim.nix",
                [
                    "antigravity-cli/agentapi-shims",
                    "antigravity-cli/proxy-overrides",
                    "antigravity-cli/shell-wrapper",
                    "antigravity-cli/shell-wrapper-atuin",
                    "claude-code/launcher-env",
                    "claude-code/wrapper-target-contract",
                    "codex/config",
                ],
            ),
            (
                "modules/agents/_rm-shim.sh",
                [
                    "antigravity-cli/agentapi-shims",
                    "antigravity-cli/proxy-overrides",
                    "antigravity-cli/shell-wrapper",
                    "antigravity-cli/shell-wrapper-atuin",
                    "claude-code/launcher-env",
                    "claude-code/wrapper-target-contract",
                    "codex/config",
                ],
            ),
            ("modules/agents/_scratch-sweep.sh", ["script-tests-agents-scratch-sweep"]),
            (
                "packages/rip/default.nix",
                [
                    "antigravity-cli/agentapi-shims",
                    "antigravity-cli/proxy-overrides",
                    "antigravity-cli/shell-wrapper",
                    "antigravity-cli/shell-wrapper-atuin",
                    "claude-code/launcher-env",
                    "claude-code/wrapper-target-contract",
                    "codex/config",
                    "script-tests-rip",
                ],
            ),
            (
                "modules/agents/claude-code/_env.nix",
                ["claude-code/launcher-env", "codex/config"],
            ),
            (
                "modules/agents/_notify.jq",
                [
                    "agents/hooks/antigravity-notify",
                    "claude-code/notify",
                    "codex/config",
                    "codex/notify",
                ],
            ),
            ("modules/base/nix-package.nix", ["script-tests-nh-thin-generations"]),
        )
        checks_data = _make_checks_data()
        for changed, expected_names in cases:
            with self.subTest(changed=changed):
                plan = scope.plan_scope([changed])
                self.assertEqual(plan["mode"], "scoped")
                selected = set(scope.select_installables(plan, checks_data))
                expected = {checks_data["runtimeChecks"][name] for name in expected_names}
                self.assertLessEqual(expected, selected)

    def test_unmapped_check_fails_closed_in_scoped_mode(self) -> None:
        """An unmapped runtime check is included and logged to stderr."""
        plan = scope.plan_scope(["modules/apps/wine-tools.nix"])
        stderr = io.StringIO()
        checks_data = _make_checks_data("brand-new/unmapped-check")
        with redirect_stderr(stderr):
            selected = scope.select_installables(plan, checks_data)
        self.assertEqual(selected, [checks_data["runtimeChecks"]["brand-new/unmapped-check"]])
        self.assertIn("brand-new/unmapped-check", stderr.getvalue())


class TestCliAndGit(unittest.TestCase):
    """Test CLI event handling, fail-closed fallbacks, and git rename detection."""

    def test_non_pull_request_events_force_full(self) -> None:
        """Push and workflow_dispatch always run full mode."""
        for event in ("push", "workflow_dispatch"):
            with self.subTest(event=event), tempfile.TemporaryDirectory() as tmp:
                out = Path(tmp) / "scope.json"
                gh_out = Path(tmp) / "gh_out"
                with patch.object(scope, "find_dead_rule_paths", return_value=[]):
                    rc = scope.main(
                        [
                            "plan",
                            "--event",
                            event,
                            "--base-sha",
                            "",
                            "--output",
                            str(out),
                            "--github-output",
                            str(gh_out),
                        ]
                    )
                self.assertEqual(rc, 0)
                data = json.loads(out.read_text(encoding="utf-8"))
                self.assertEqual(data["mode"], "full")
                self.assertEqual(gh_out.read_text(encoding="utf-8"), "mode=full\n")

    def test_missing_or_invalid_base_sha_fails_closed_to_full(self) -> None:
        """Missing or nonexistent base SHAs fall back to full mode."""
        for bad_sha in ("", "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"):
            with self.subTest(base_sha=bad_sha), tempfile.TemporaryDirectory() as tmp:
                out = Path(tmp) / "scope.json"
                stderr = io.StringIO()
                with (
                    patch.object(scope, "find_dead_rule_paths", return_value=[]),
                    redirect_stderr(stderr),
                ):
                    rc = scope.main(
                        [
                            "plan",
                            "--event",
                            "pull_request",
                            "--base-sha",
                            bad_sha,
                            "--output",
                            str(out),
                        ]
                    )
                self.assertEqual(rc, 0)
                data = json.loads(out.read_text(encoding="utf-8"))
                self.assertEqual(data["mode"], "full")
                self.assertIn("falling back to full mode", stderr.getvalue())

    def test_git_rename_from_module_to_docs_is_not_skipped(self) -> None:
        """Renaming modules/foo.nix to docs/foo.md reports both paths via --no-renames."""
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            _git(repo, "init", "-b", "main")
            _git(repo, "config", "user.email", "test@example.invalid")
            _git(repo, "config", "user.name", "Scope Test")
            (repo / "modules").mkdir()
            (repo / "modules" / "foo.nix").write_text("{ }\n", encoding="utf-8")
            _git(repo, "add", ".")
            _git(repo, "commit", "-m", "base")
            base_sha = _git(repo, "rev-parse", "HEAD")

            (repo / "docs").mkdir()
            _git(repo, "mv", "modules/foo.nix", "docs/foo.md")
            _git(repo, "commit", "-m", "rename module to docs")

            changed = scope.collect_git_changed_files(base_sha, repo_dir=repo)
            plan = scope.plan_scope(changed)
            self.assertEqual(changed, ["docs/foo.md", "modules/foo.nix"])
            self.assertEqual(plan["mode"], "scoped")

    def test_select_targeted_without_checks_json(self) -> None:
        """Targeted mode prints quoted installables without requiring checks JSON."""
        with tempfile.TemporaryDirectory() as tmp:
            scope_path = Path(tmp) / "scope.json"
            scope_path.write_text(
                json.dumps(
                    {
                        "mode": "targeted",
                        "reason": "test",
                        "changed_files": ["docs/technical-writing/banned-phrases.txt"],
                        "targeted_checks": [
                            "script-tests-docs-style",
                            "script-tests-docs-style-wrapper-inputs",
                        ],
                    }
                ),
                encoding="utf-8",
            )
            stdout = io.StringIO()
            with redirect_stdout(stdout):
                rc = scope.main(["select", "--scope", str(scope_path)])
            self.assertEqual(rc, 0)
            self.assertEqual(
                stdout.getvalue().splitlines(),
                [
                    'path:.#checks.x86_64-linux."script-tests-docs-style"',
                    'path:.#checks.x86_64-linux."script-tests-docs-style-wrapper-inputs"',
                ],
            )

    def test_select_full_rejects_empty_checks(self) -> None:
        """Full mode exits non-zero when checks JSON has no checks."""
        with tempfile.TemporaryDirectory() as tmp:
            scope_path = Path(tmp) / "scope.json"
            checks_path = Path(tmp) / "checks.json"
            scope_path.write_text(
                json.dumps(
                    {
                        "mode": "full",
                        "reason": "test",
                        "changed_files": [],
                        "targeted_checks": [],
                    }
                ),
                encoding="utf-8",
            )
            checks_data: dict[str, Any] = {"checks": {}, "hosts": [], "runtimeChecks": {}}
            checks_path.write_text(json.dumps(checks_data), encoding="utf-8")
            stderr = io.StringIO()
            with redirect_stderr(stderr):
                rc = scope.main(
                    [
                        "select",
                        "--scope",
                        str(scope_path),
                        "--checks-json",
                        str(checks_path),
                    ]
                )
            self.assertEqual(rc, 1)
            self.assertIn("no checks", stderr.getvalue())

    def test_select_rejects_stale_rule_key(self) -> None:
        """Select exits non-zero when RUNTIME_CHECK_RULES names a check missing from the flake."""
        checks_data = _make_checks_data()
        checks_data["allNames"].remove("font-packages")
        with tempfile.TemporaryDirectory() as tmp:
            scope_path = Path(tmp) / "scope.json"
            checks_path = Path(tmp) / "checks.json"
            scope_path.write_text(
                json.dumps(
                    {
                        "mode": "scoped",
                        "reason": "test",
                        "changed_files": ["modules/lib/fonts.nix"],
                        "targeted_checks": [],
                    }
                ),
                encoding="utf-8",
            )
            checks_path.write_text(json.dumps(checks_data), encoding="utf-8")
            stderr = io.StringIO()
            with redirect_stderr(stderr):
                rc = scope.main(
                    [
                        "select",
                        "--scope",
                        str(scope_path),
                        "--checks-json",
                        str(checks_path),
                    ]
                )
            self.assertEqual(rc, 1)
            self.assertIn("font-packages", stderr.getvalue())

    def test_select_covers_only_the_evaluated_groups(self) -> None:
        """A mapped check that another job evaluates is neither stale nor selected."""
        checks_data = _make_checks_data()
        plan = scope.plan_scope(["flake.lock"])
        everything = scope.select_installables(plan, checks_data)
        target = checks_data["runtimeChecks"].pop("font-packages")
        del checks_data["checks"]["font-packages"]
        selected = scope.select_installables(plan, checks_data)
        self.assertEqual(sorted([*selected, target]), sorted(everything))

    def test_select_rejects_mapped_check_that_is_not_runtime(self) -> None:
        """A mapped check that lost its runtime flag would silently stop running."""
        checks_data = _make_checks_data()
        del checks_data["runtimeChecks"]["font-packages"]
        with self.assertRaisesRegex(ValueError, "non-runtime checks: font-packages"):
            scope.select_installables(scope.plan_scope(["flake.lock"]), checks_data)

    def test_find_dead_rule_paths_checks_existence_and_kind(self) -> None:
        """Directory rules require directories and exact rules require files."""
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            (repo / "dir-ok").mkdir()
            (repo / "file-ok.nix").write_text("{}\n", encoding="utf-8")
            (repo / "dir-actually-file").write_text("{}\n", encoding="utf-8")
            (repo / "file-actually-dir").mkdir()
            rules = {
                "fake/check": (
                    "dir-ok/",
                    "file-ok.nix",
                    "missing.nix",
                    "missing-dir/",
                    "dir-actually-file/",
                    "file-actually-dir",
                )
            }
            with patch.dict(scope.RUNTIME_CHECK_RULES, rules, clear=True):
                self.assertEqual(
                    scope.find_dead_rule_paths(repo),
                    [
                        "dir-actually-file/",
                        "file-actually-dir",
                        "missing-dir/",
                        "missing.nix",
                    ],
                )

    def test_plan_fails_when_rule_path_missing_from_checkout(self) -> None:
        """Plan exits non-zero on every event when a rule path is absent."""
        script_path = REPO_ROOT / ".github" / "scripts" / "check-compliance-scope.py"
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            _git(repo, "init", "-b", "main")
            _git(repo, "config", "user.email", "test@example.invalid")
            _git(repo, "config", "user.name", "Scope Test")
            (repo / "README.md").write_text("base\n", encoding="utf-8")
            _git(repo, "add", ".")
            _git(repo, "commit", "-m", "base")
            base_sha = _git(repo, "rev-parse", "HEAD")

            out = repo / "scope.json"
            for event, sha in (
                ("pull_request", base_sha),
                ("pull_request", ""),
                ("push", ""),
                ("workflow_dispatch", ""),
            ):
                with self.subTest(event=event, base_sha=sha):
                    proc = subprocess.run(
                        [
                            sys.executable,
                            str(script_path),
                            "plan",
                            "--event",
                            event,
                            "--base-sha",
                            sha,
                            "--output",
                            str(out),
                        ],
                        cwd=repo,
                        check=False,
                        capture_output=True,
                        text=True,
                    )
                    self.assertEqual(proc.returncode, 1)
                    self.assertIn("paths missing from the tree", proc.stderr)
                    self.assertFalse(out.exists())


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]])
