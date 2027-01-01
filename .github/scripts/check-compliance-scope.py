#!/usr/bin/env python3
# Copyright (c) 2026 Bad3r
"""Determine which compliance evaluation and runtime checks a CI run must execute."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path
from typing import TYPE_CHECKING, Any, TypedDict

if TYPE_CHECKING:
    from collections.abc import Sequence

SYSTEM = "x86_64-linux"

# Exact paths that force a full evaluation and every runtime check.
FULL_TRIGGER_PATHS: frozenset[str] = frozenset(
    {
        "flake.nix",
        "flake.lock",
        ".github/workflows/check.yml",
        ".github/check-compliance.nix",
        ".github/scripts/eval-compliance.sh",
        ".github/tests/check-compliance.nix",
        ".github/scripts/check-compliance-scope.py",
        "modules/hosts/common/custom-overlays-base.nix",
        "modules/meta/nixpkgs-allowed-unfree.nix",
        "modules/meta/systems.nix",
        "modules/meta/flake-output.nix",
    }
)

# Directory prefixes that force a full evaluation and every runtime check.
FULL_TRIGGER_PREFIXES: tuple[str, ...] = (
    ".github/actions/install-nix/",
    "modules/configurations/",
)

# Exempt files outside modules/ that run targeted checks without a full flake eval.
EVAL_EXEMPT_PATHS: frozenset[str] = frozenset(
    {
        "docs/technical-writing/banned-phrases.txt",
        ".github/scripts/upstream-tracker.sh",
    }
)

CODEX_EXEC_POLICY_INPUTS = (
    "modules/agents/codex/",
    "modules/agents/_rm-shim.nix",
    "modules/agents/_rm-shim.sh",
    "modules/agents/_session-tmpdir.nix",
)
CODEX_CONFIG_INPUTS = (
    "modules/agents/codex/",
    "modules/agents/_harness-tmp.nix",
    "modules/agents/_notify.jq",
    "modules/agents/_plugin-options.nix",
    "modules/agents/_plugins.nix",
    "modules/agents/_rm-shim.nix",
    "modules/agents/_rm-shim.sh",
    "modules/agents/_session-tmpdir.nix",
    "modules/agents/claude-code/_env.nix",
    "modules/agents/mcp.nix",
    "modules/agents/mcp/",
    "modules/agents/hooks/",
    "packages/rip/",
)

# Rules ending in "/" match by directory prefix; all others match by exact path.
RUNTIME_CHECK_RULES: dict[str, tuple[str, ...]] = {
    "agents/hooks/antigravity-notify": (
        "modules/agents/hooks/antigravity-notify.nix",
        "modules/agents/hooks/_antigravity-notify.sh",
        "tests/antigravity-notify/",
        "modules/agents/_notify.jq",
        "modules/agents/hooks.nix",
    ),
    "agents/hooks/backup-guard": (
        "modules/agents/hooks/",
        "modules/agents/hooks.nix",
        "tests/agent-hook-cases/",
        "modules/agents/scratch-dir.nix",
    ),
    "agents/hooks/round-report": (
        "modules/agents/hooks/round-report.nix",
        "tests/round-report/",
        "modules/agents/hooks/round-report.py",
        "modules/agents/hooks.nix",
        "modules/agents/scratch-dir.nix",
    ),
    "agents/hooks/scratch-guard": (
        "modules/agents/hooks/",
        "modules/agents/hooks.nix",
        "tests/agent-hook-cases/",
        "modules/agents/scratch-dir.nix",
    ),
    "agents/hooks/scratch-guard-tmpdir": (
        "modules/agents/hooks/",
        "modules/agents/hooks.nix",
        "modules/agents/scratch-dir.nix",
    ),
    "agents/hooks/shell-wrapper-guard": (
        "modules/agents/hooks/",
        "modules/agents/hooks.nix",
        "tests/agent-hook-cases/",
    ),
    "antigravity-cli/activation-merge": (
        "modules/agents/antigravity-cli/",
        "tests/antigravity-cli/activation-merge.sh",
        "modules/agents/_plugins.nix",
        "modules/agents/mcp.nix",
        "modules/agents/mcp/",
        "modules/agents/hooks/",
    ),
    "antigravity-cli/agentapi-shims": (
        "modules/agents/antigravity-cli/",
        "tests/antigravity-cli/agentapi-shims.sh",
        "modules/agents/_rm-shim.nix",
        "modules/agents/_rm-shim.sh",
        "packages/rip/",
    ),
    "antigravity-cli/binary-patches": (
        "modules/agents/antigravity-cli/",
        "tests/antigravity-cli/binary-patches.sh",
        "tests/antigravity-cli/binary_patches.py",
        "tests/antigravity-cli/binary_patch_overrides.py",
        "modules/apps/antigravity-hub/",
    ),
    "antigravity-cli/prompt-templates": (
        "modules/agents/antigravity-cli/",
        "tests/antigravity-cli/fake_gemini.py",
        "tests/antigravity-cli/prompt-templates.sh",
        "modules/agents/_harness-tmp.nix",
        "modules/agents/_rm-shim.nix",
        "modules/agents/_rm-shim.sh",
        "modules/agents/_session-tmpdir.nix",
        "modules/agents/scratch-dir.nix",
        "packages/rip/",
    ),
    "antigravity-cli/proxy-overrides": (
        "modules/agents/antigravity-cli/",
        "tests/antigravity-cli/proxy-overrides.sh",
        "tests/antigravity-cli/proxy_overrides_test.py",
        "tests/antigravity-cli/proxy_startup.py",
        "modules/agents/_harness-tmp.nix",
        "modules/agents/_rm-shim.nix",
        "modules/agents/_rm-shim.sh",
        "modules/agents/_session-tmpdir.nix",
        "packages/rip/",
    ),
    "antigravity-cli/shell-wrapper": (
        "modules/agents/antigravity-cli/",
        "tests/antigravity-cli/rm-shim-mount-guard.sh",
        "tests/antigravity-cli/shell-wrapper.sh",
        "modules/agents/_rm-shim.nix",
        "modules/agents/_rm-shim.sh",
        "modules/agents/_session-tmpdir.nix",
        "modules/agents/scratch-dir.nix",
        "packages/rip/",
    ),
    "antigravity-cli/shell-wrapper-atuin": (
        "modules/agents/antigravity-cli/",
        "tests/antigravity-cli/shell-wrapper-atuin.sh",
        "modules/agents/_rm-shim.nix",
        "modules/agents/_rm-shim.sh",
        "modules/agents/_session-tmpdir.nix",
        "modules/shell/",
        "packages/rip/",
    ),
    "apps/browser-fetch": (
        "packages/browser-fetch/",
        "packages/camoucat/",
        "modules/apps/browser-fetch.nix",
    ),
    "apps/tcpdump-argv-filter": (
        "modules/apps/tcpdump.nix",
        "modules/apps/_tcpdump-argv-filter.c",
        "modules/apps/_tcpdump-argv-filter-check.sh",
    ),
    "apps/cpc-interrupt": (
        "modules/apps/cpc.nix",
        "modules/apps/_cpc.sh",
        "modules/apps/_cpc-check.sh",
    ),
    "apps/build-sh-completion-zsh-parse": (
        "modules/apps/build-sh-completion.nix",
        "modules/apps/_build-sh-completion.zsh",
        "build.sh",
    ),
    "apps/kagi-search": (
        "packages/kagi-search/",
        "packages/browser-fetch/",
        "packages/camoucat/",
        "modules/apps/kagi-search.nix",
        "modules/apps/browser-fetch.nix",
    ),
    "apps/markitdown-formats": ("modules/apps/markitdown.nix", "tests/markitdown/"),
    "apps/qbittorrent-webui-add-dialog": (
        "modules/apps/qbittorrent-webui.nix",
        "modules/apps/_qbittorrent-webui.sh",
        "tests/qbittorrent-webui/",
    ),
    "apps/readpdf": (
        "modules/apps/readpdf.nix",
        "modules/apps/_readpdf.sh",
        "tests/readpdf/",
    ),
    "apps/rclone-proton-drive-sync": (
        "modules/apps/rclone/",
        "tests/rclone-proton-drive-sync/",
    ),
    "apps/rclone-protondrive-otp": (
        "modules/apps/rclone/",
        "tests/rclone-protondrive-otp/",
    ),
    "apps/video-cache-tree-order": (
        "modules/apps/video-cache.nix",
        "tests/video-cache/",
        "packages/video-cache/",
    ),
    "apps/warp-devices": (
        "modules/apps/warp-devices.nix",
        "packages/warp-devices/",
    ),
    "browsers/darkreader-palette-refresh": (
        "modules/browsers/",
        "tests/darkreader-palette-refresh/",
        "modules/stylix/",
    ),
    "claude-code/activation-merge": (
        "modules/agents/claude-code/",
        "tests/claude-code/activation-merge.sh",
        "modules/agents/_plugins.nix",
        "modules/agents/mcp.nix",
        "modules/agents/mcp/",
        "modules/agents/hooks/",
    ),
    "claude-code/launcher-env": (
        "modules/agents/claude-code/",
        "tests/claude-code/launcher-env.sh",
        "modules/agents/_harness-tmp.nix",
        "modules/agents/_rm-shim.nix",
        "modules/agents/_rm-shim.sh",
        "modules/agents/_session-tmpdir.nix",
        "modules/agents/scratch-dir.nix",
        "packages/rip/",
        "packages/tweakcc/",
    ),
    "claude-code/notify": (
        "modules/agents/claude-code/",
        "modules/agents/hooks/claude-notify.nix",
        "modules/agents/_notify.jq",
    ),
    "claude-code/wrapper-target-contract": (
        "modules/agents/claude-code/",
        "tests/claude-code/wrapper-target.mjs",
        "tests/claude-code/wrapper-target.sh",
        "modules/agents/_harness-tmp.nix",
        "modules/agents/_rm-shim.nix",
        "modules/agents/_rm-shim.sh",
        "modules/agents/_session-tmpdir.nix",
        "modules/agents/scratch-dir.nix",
        "packages/rip/",
        "packages/tweakcc/",
        "modules/apps/tweakcc/",
    ),
    "codex/browser-cache": CODEX_CONFIG_INPUTS,
    "codex/config": CODEX_CONFIG_INPUTS,
    "codex/no-openai-telemetry": (
        "modules/agents/codex/",
        "tests/codex/no-openai-telemetry.sh",
        "modules/agents/_plugin-options.nix",
        "modules/agents/_plugins.nix",
        "modules/agents/mcp.nix",
        "modules/agents/mcp/",
    ),
    "codex/notify": (
        "modules/agents/codex/",
        "tests/codex/notify.sh",
        "modules/agents/hooks/",
        "modules/agents/_notify.jq",
    ),
    "codex/exec-policy-paths": (
        *CODEX_EXEC_POLICY_INPUTS,
        "tests/codex/exec-policy-paths.sh",
    ),
    "codex/trash-shims": (
        *CODEX_EXEC_POLICY_INPUTS,
        "packages/rip/",
        "tests/codex/trash-shims.sh",
    ),
    "codex/web-run-contract": (
        "modules/agents/codex/",
        "packages/kagi-search/",
        "modules/apps/kagi-search.nix",
    ),
    "font-packages": (
        "modules/meta/font-checks.nix",
        "packages/private-fonts/",
        "modules/stylix/",
        "modules/lib/fonts.nix",
        "modules/hosts/common/fonts.nix",
        "modules/hosts/common/office-fonts.nix",
        "modules/hosts/songbird/",
    ),
    "portal-gnome-keyring-interface-parity": (
        "modules/hosts/common/checks.nix",
        "tests/portal-interface-parity/",
        "modules/hosts/common/gsettings.nix",
        "modules/hosts/common/gnome-keyring.nix",
    ),
    "portal-gtk-interface-parity": (
        "modules/hosts/common/checks.nix",
        "tests/portal-interface-parity/",
        "modules/hosts/common/gsettings.nix",
    ),
    "portal-gtk-policy-parity": (
        "modules/hosts/common/checks.nix",
        "tests/portal-interface-parity/",
        "modules/hosts/common/gsettings.nix",
    ),
    "shell/cmd-clipboard": (
        "modules/shell/_cmd-clipboard.sh",
        "modules/shell/cmd-clipboard.nix",
        "tests/cmd-clipboard/",
    ),
    "shell/zsh-startup": (
        "modules/shell/zsh/",
        "tests/zsh-startup/",
        "packages/cp-progress/",
        "modules/apps/kitty/home.nix",
        "modules/apps/lazygit/home.nix",
    ),
    "songbird/qbittorrent-webui-root": (
        "modules/hosts/songbird/qbittorrent-webui.nix",
        "tests/songbird-qbittorrent-webui/",
        "modules/hosts/songbird/qbittorrent-webui/",
        "modules/lib/octicons.nix",
        "modules/lib/octicons/",
        "modules/stylix/",
    ),
    "workloads-vm-sleep-unit": (
        "modules/workloads/vms/sleep.nix",
        "modules/workloads/vms/_vm-sleep.py",
        "modules/workloads/vms/_vm-sleep-test.py",
    ),
    "script-tests-agents-scratch-sweep": (
        "modules/meta/script-tests.nix",
        "tests/agents-scratch-sweep/",
        "modules/agents/_harness-tmp.nix",
        "modules/agents/scratch-dir.nix",
        "modules/agents/_scratch-sweep.sh",
    ),
    "script-tests-codex-git-placeholder": (
        "modules/meta/script-tests.nix",
        "tests/codex-git-placeholder/",
        "modules/agents/codex/git-placeholder.nix",
    ),
    "script-tests-apps-catalog-sync": (
        "modules/meta/script-tests.nix",
        "tests/apps-catalog-sync/",
        "modules/meta/hooks/_apps-catalog-sync.sh",
    ),
    "script-tests-backup-guard": (
        "modules/meta/script-tests.nix",
        "tests/backup-guard/",
        "modules/agents/hooks/backup-guard.py",
    ),
    "script-tests-cache-coverage": (
        "modules/meta/script-tests.nix",
        "tests/cache-coverage/",
        "scripts/cache-coverage.sh",
        "scripts/lib/secrets-guard.sh",
        "scripts/lib/flake-ref.sh",
    ),
    "script-tests-cache-coverage-wrapper-inputs": (
        "modules/meta/script-tests.nix",
        "tests/cache-coverage/wrapper-inputs.sh",
        "scripts/cache-coverage.sh",
        "scripts/lib/secrets-guard.sh",
        "scripts/lib/flake-ref.sh",
        "modules/packages/cache-coverage.nix",
    ),
    "script-tests-camoucat-update": (
        "modules/meta/script-tests.nix",
        "tests/camoucat-update/",
        "packages/camoucat/update.py",
        "packages/camoucat/default.nix",
        "scripts/updater_bootstrap.py",
        "scripts/updater/",
    ),
    "script-tests-git-fork-reset": (
        "modules/meta/script-tests.nix",
        "tests/git-fork-reset/",
        "modules/apps/_git-fork-reset.sh",
    ),
    "script-tests-restringer-update": (
        "modules/meta/script-tests.nix",
        "tests/restringer-update/",
        "packages/restringer/update.py",
        "packages/restringer/default.nix",
        "scripts/updater_bootstrap.py",
        "scripts/updater/",
    ),
    "script-tests-ci-check-compliance-scope": (
        "modules/meta/script-tests.nix",
        "tests/ci-check-compliance-scope/",
        ".github/scripts/check-compliance-scope.py",
    ),
    "script-tests-ci-gh-read": (
        "modules/meta/script-tests.nix",
        "tests/ci-gh-read/",
        ".github/actions/gh-read/",
    ),
    "script-tests-ci-upstream-tracker": (
        "modules/meta/script-tests.nix",
        "tests/ci-upstream-tracker/",
        ".github/scripts/upstream-tracker.sh",
    ),
    "script-tests-cp-progress": (
        "modules/meta/script-tests.nix",
        "tests/cp-progress/",
        "packages/cp-progress/",
    ),
    "script-tests-direnv": (
        "modules/meta/script-tests.nix",
        "tests/direnv/",
        "modules/apps/direnv/home.nix",
        "modules/apps/direnv/_stdlib.sh",
    ),
    "script-tests-dnsleak": (
        "modules/meta/script-tests.nix",
        "tests/dnsleak/",
        "packages/dnsleak/",
        "modules/apps/dnsleak/",
    ),
    "script-tests-docs-style": (
        "modules/meta/script-tests.nix",
        "tests/docs-style/",
        "docs/technical-writing/banned-phrases.txt",
        "modules/meta/hooks/docs-style.nix",
        "modules/meta/hooks/_docs-style.sh",
    ),
    "script-tests-docs-style-wrapper-inputs": (
        "modules/meta/script-tests.nix",
        "tests/docs-style/",
        "docs/technical-writing/banned-phrases.txt",
        "modules/meta/hooks/docs-style.nix",
        "modules/meta/hooks/_docs-style.sh",
    ),
    "script-tests-duplicati-r2-generator": (
        "modules/meta/script-tests.nix",
        "tests/duplicati-r2-generator/",
        "modules/services/duplicati-r2.nix",
        "modules/services/_duplicati-r2-generate-units.sh",
        "modules/hosts/songbird/",
    ),
    "script-tests-duplicati-r2-repair": (
        "modules/meta/script-tests.nix",
        "tests/duplicati-r2-repair/",
        "scripts/duplicati-r2-repair.sh",
        "modules/services/duplicati-r2.nix",
        "modules/services/_duplicati-r2-backup.sh",
        "modules/services/_duplicati-r2-target-setup.sh",
        "modules/hosts/songbird/",
    ),
    "script-tests-duplicati-r2-restore": (
        "modules/meta/script-tests.nix",
        "tests/duplicati-r2-restore/",
        "scripts/duplicati/duplicati-r2-restore.sh",
    ),
    "script-tests-duplicati-r2-units": (
        "modules/meta/script-tests.nix",
        "tests/duplicati-r2-units/",
        "modules/services/duplicati-r2.nix",
        "modules/services/_duplicati-r2-backup.sh",
        "modules/services/_duplicati-r2-target-setup.sh",
        "modules/services/_duplicati-r2-verify.sh",
        "modules/hosts/songbird/",
    ),
    "script-tests-display-hotplug": (
        "modules/meta/script-tests.nix",
        "tests/display-hotplug/",
        "modules/apps/i3wm/_display-hotplug.py",
    ),
    "script-tests-flameshot": (
        "modules/meta/script-tests.nix",
        "tests/flameshot/",
        "modules/apps/flameshot/home.nix",
    ),
    "script-tests-flake-ref": (
        "modules/meta/script-tests.nix",
        "tests/flake-ref/",
        "scripts/lib/flake-ref.sh",
    ),
    "script-tests-fdf": (
        "modules/meta/script-tests.nix",
        "tests/fdf/",
        "packages/fdf/",
    ),
    "script-tests-heavy-builds": (
        "modules/meta/script-tests.nix",
        "tests/heavy-builds/",
        "scripts/lib/heavy-builds.sh",
        "scripts/heavy-builds.txt",
    ),
    "script-tests-generation-manager": (
        "modules/meta/script-tests.nix",
        "tests/generation-manager/",
        "modules/apps/generation-manager.nix",
        "modules/apps/_generation-manager.sh",
    ),
    "script-tests-git-mirror-sync": (
        "modules/meta/script-tests.nix",
        "tests/git-mirror-sync/",
        "modules/git/",
    ),
    "script-tests-git-worktree-remove-safe": (
        "modules/meta/script-tests.nix",
        "tests/git-worktree-remove-safe/",
        "scripts/git-worktree-remove-safe.sh",
    ),
    "script-tests-i3-window-rules": (
        "modules/meta/script-tests.nix",
        "tests/i3-window-rules/",
        "modules/apps/i3wm/",
    ),
    "script-tests-install-fork-sync-workflow": (
        "modules/meta/script-tests.nix",
        "tests/install-fork-sync-workflow/",
        "scripts/install-fork-sync-workflow.sh",
    ),
    "script-tests-kernel-reboot-required": (
        "modules/meta/script-tests.nix",
        "tests/kernel-reboot-required/",
        "scripts/check-kernel-reboot-required.sh",
    ),
    "script-tests-kitty-ssh-url-handler": (
        "modules/meta/script-tests.nix",
        "tests/kitty-ssh-url-handler/",
        "packages/kitty-ssh-url-handler/",
        "modules/apps/kitty/",
    ),
    "script-tests-marktext": (
        "modules/meta/script-tests.nix",
        "tests/marktext/",
        "modules/apps/marktext/_apply-settings.py",
    ),
    "script-tests-nh-thin-generations": (
        "modules/meta/script-tests.nix",
        "tests/nh-thin-generations/",
        "modules/base/nix-package.nix",
        "modules/hosts/common/nh.nix",
        "modules/hosts/common/nh-thin-generations.sh",
        "modules/hosts/songbird/",
    ),
    "script-tests-post-checkout": (
        "modules/meta/script-tests.nix",
        "tests/post-checkout/",
        "scripts/hooks/git/post-checkout",
    ),
    "script-tests-pr-comments-mgmt": (
        "modules/meta/script-tests.nix",
        "tests/pr-comments-mgmt/",
        "scripts/gh-cli/pr-comments-mgmt.sh",
    ),
    "script-tests-prune-old-stashes": (
        "modules/meta/script-tests.nix",
        "tests/prune-old-stashes/",
        "scripts/prune-old-stashes.sh",
    ),
    "script-tests-prune-old-stashes-wrapper-inputs": (
        "modules/meta/script-tests.nix",
        "tests/prune-old-stashes/",
        "scripts/prune-old-stashes.sh",
        "modules/meta/prune-old-stashes-package.nix",
    ),
    "script-tests-prune-stale-worktrees": (
        "modules/meta/script-tests.nix",
        "tests/prune-stale-worktrees/",
        "scripts/prune-stale-worktrees.sh",
        "scripts/git-worktree-remove-safe.sh",
    ),
    "script-tests-python-docs-publisher": (
        "modules/meta/script-tests.nix",
        "tests/python-docs-publisher/",
        "modules/git/",
    ),
    "script-tests-rip": (
        "modules/meta/script-tests.nix",
        "tests/rip/",
        "packages/rip/",
    ),
    "script-tests-rip-expire-trash": (
        "modules/meta/script-tests.nix",
        "tests/rip-expire-trash/",
        "modules/apps/rip.nix",
        "modules/apps/_rip-expire-trash.py",
        "modules/hosts/songbird/",
    ),
    "script-tests-spwn": (
        "modules/meta/script-tests.nix",
        "tests/spwn/",
        "modules/apps/_spwn.sh",
        "modules/apps/spwn.nix",
    ),
    "script-tests-update-gecko-userscripts": (
        "modules/meta/script-tests.nix",
        "tests/update-gecko-userscripts/",
        "flake.nix",
        "scripts/update-gecko-userscripts.py",
        "modules/browsers/_gecko-nixpkgs-review-gha.user.js",
        "modules/browsers/_gecko-userscripts.json",
        "scripts/updater/",
    ),
    "script-tests-run-packages-updaters": (
        "modules/meta/script-tests.nix",
        "tests/run-packages-updaters/",
        "scripts/run-packages-updaters.sh",
    ),
    "script-tests-secrets-guard": (
        "modules/meta/script-tests.nix",
        "tests/secrets-guard/",
        "scripts/lib/secrets-guard.sh",
    ),
    "script-tests-secrets-guard-gitignore-contract": (
        "modules/meta/script-tests.nix",
        "tests/secrets-guard/gitignore-contract.sh",
        ".gitignore",
        "scripts/lib/secrets-guard.sh",
    ),
    "workloads-reconciler-media": (
        "modules/workloads/vms/units.nix",
        "modules/workloads/vms/_reconciler.py",
        "modules/workloads/vms/_reconciler-test.py",
    ),
    "script-tests-sss-nix-repair": (
        "modules/meta/script-tests.nix",
        "tests/sss-nix-repair/",
        "packages/sss-nix-repair/",
    ),
    "script-tests-updater-lib": (
        "modules/meta/script-tests.nix",
        "tests/updater-lib/",
        "scripts/updater/",
    ),
    "script-tests-pre-commit-config-sync": (
        "modules/meta/script-tests.nix",
        "tests/pre-commit-config-sync/",
        "modules/meta/hooks/_pre-commit-config-sync.sh",
    ),
    "script-tests-sync-pre-commit-hooks": (
        "modules/meta/script-tests.nix",
        "tests/sync-pre-commit-hooks/",
        "scripts/hooks/",
    ),
    "script-tests-url-catalog-add": (
        "modules/meta/script-tests.nix",
        "tests/url-catalog-add/",
        "scripts/url-catalog-add.py",
    ),
    "script-tests-usbguard-ensure-allow": (
        "modules/meta/script-tests.nix",
        "tests/usbguard-ensure-allow/",
        "scripts/usbguard-ensure-allow.py",
    ),
}

# Scans every tests/**/*.sh. Deliberately absent from RUNTIME_CHECK_RULES: a
# "tests/" rule there would mark every suite as covered, so a new unmapped suite
# would skip the flake evaluation, and mapping it at all would drop it from
# scoped runs that match none of its rules.
BUILD_TIME_SHELL_CHECK = "build-time-shell"

# Scans every *.sh in the tree, so it is absent from RUNTIME_CHECK_RULES for the
# same reason.
SHELLCHECK_TREE_CHECK = "shellcheck-tree"

EXEMPT_WORKFLOW_KEEP_FULL_EVAL: frozenset[str] = frozenset(
    {
        ".github/workflows/check.yml",
        ".github/workflows/cache-push.yml",
    }
)


class ScopePlan(TypedDict):
    """JSON plan emitted by the plan subcommand."""

    mode: str
    reason: str
    changed_files: list[str]
    targeted_checks: list[str]


def _is_full_trigger(path: str) -> bool:
    """Return True if path requires a full flake evaluation and all runtime checks."""
    return path in FULL_TRIGGER_PATHS or any(
        path.startswith(prefix) for prefix in FULL_TRIGGER_PREFIXES
    )


def _is_inert_path(path: str) -> bool:
    """Return True if path cannot affect Nix evaluation or any runtime check."""
    # Root Markdown files only; never exempt modules/**/*.md (agent templates are inputs).
    if "/" not in path and path.endswith(".md"):
        return True
    if path.startswith("docs/") and path != "docs/technical-writing/banned-phrases.txt":
        return True
    if path.startswith(("scripts/", "tests/")) and path.endswith(".md") and path.count("/") == 1:
        return True
    # Review eval cases sit outside modules/, and no check reads them.
    if path.startswith((".github/ISSUE_TEMPLATE/", ".claude/code-review/")):
        return True
    return (
        path.startswith(".github/workflows/")
        and path.endswith(".yml")
        and path.count("/") == 2  # noqa: PLR2004
        and path not in EXEMPT_WORKFLOW_KEEP_FULL_EVAL
    )


def _targeted_checks_for_exempt_path(path: str) -> tuple[str, ...] | None:
    """Return targeted runtime checks for an eval-exempt path, or None if not exempt."""
    if _is_inert_path(path):
        return ()
    if path in EVAL_EXEMPT_PATHS or (path.startswith("tests/") and path.count("/") >= 2):  # noqa: PLR2004
        checks = tuple(
            name
            for name, rules in RUNTIME_CHECK_RULES.items()
            if any(_matches_rule(path, rule) for rule in rules)
        )
        return checks or None
    return None


def find_dead_rule_paths(repo_root: Path | None = None) -> list[str]:
    """Return sorted RUNTIME_CHECK_RULES paths missing or of the wrong kind in repo_root."""
    root = repo_root if repo_root is not None else Path.cwd()
    dead: set[str] = set()
    for rules in RUNTIME_CHECK_RULES.values():
        for rule in rules:
            target = root / rule
            exists = target.is_dir() if rule.endswith("/") else target.is_file()
            if not exists:
                dead.add(rule)
    return sorted(dead)


def _matches_rule(path: str, rule: str) -> bool:
    """Return True if path matches an exact or directory-prefix rule."""
    if rule.endswith("/"):
        return path.startswith(rule)
    return path == rule


def _normalize_paths(raw_paths: Sequence[str]) -> list[str]:
    """Strip leading ./ and deduplicate while preserving deterministic sorted order."""
    normalized: set[str] = set()
    for raw in raw_paths:
        cleaned = raw.strip()
        if not cleaned:
            continue
        while cleaned.startswith("./"):
            cleaned = cleaned[2:]
        if cleaned:
            normalized.add(cleaned)
    return sorted(normalized)


def plan_scope(changed_paths: Sequence[str]) -> ScopePlan:
    """Classify a PR's changed paths into skip, targeted, scoped, or full."""
    files = _normalize_paths(changed_paths)
    if not files:
        return {
            "mode": "skip",
            "reason": "no changed files detected",
            "changed_files": [],
            "targeted_checks": [],
        }

    for path in files:
        if _is_full_trigger(path):
            return {
                "mode": "full",
                "reason": f"global trigger changed: {path}",
                "changed_files": files,
                "targeted_checks": [],
            }

    targeted: set[str] = set()
    for path in files:
        checks = _targeted_checks_for_exempt_path(path)
        if checks is None:
            return {
                "mode": "scoped",
                "reason": f"nix-relevant path changed: {path}",
                "changed_files": files,
                "targeted_checks": [],
            }
        targeted.update(checks)

    # The tree-wide shell checks are added only once every path is known to be
    # exempt, so they never count as path coverage. ShellCheck comes before the
    # skip below, because docs/ is inert but has a script too.
    if any(path.endswith(".sh") for path in files):
        targeted.add(SHELLCHECK_TREE_CHECK)

    if not targeted:
        return {
            "mode": "skip",
            "reason": "only inert files changed",
            "changed_files": files,
            "targeted_checks": [],
        }

    if any(path.startswith("tests/") and path.endswith(".sh") for path in files):
        targeted.add(BUILD_TIME_SHELL_CHECK)

    return {
        "mode": "targeted",
        "reason": "only eval-exempt files changed",
        "changed_files": files,
        "targeted_checks": sorted(targeted),
    }


def collect_git_changed_files(base_sha: str, repo_dir: Path | None = None) -> list[str]:
    """Return paths changed between base_sha merge-base and HEAD without rename collapsing."""
    if not base_sha:
        msg = "missing pull request base SHA"
        raise ValueError(msg)

    cwd = str(repo_dir) if repo_dir is not None else None
    verify = subprocess.run(
        ["git", "rev-parse", "--verify", f"{base_sha}^{{commit}}"],
        cwd=cwd,
        check=False,
        capture_output=True,
        text=True,
    )
    if verify.returncode != 0:
        detail = verify.stderr.strip() or f"exit {verify.returncode}"
        msg = f"invalid base SHA {base_sha!r}: {detail}"
        raise RuntimeError(msg)

    diff = subprocess.run(
        ["git", "diff", "-z", "--name-only", "--no-renames", f"{base_sha}...HEAD"],
        cwd=cwd,
        check=False,
        capture_output=True,
    )
    if diff.returncode != 0:
        detail = diff.stderr.decode("utf-8", errors="replace").strip() or f"exit {diff.returncode}"
        msg = f"git diff failed: {detail}"
        raise RuntimeError(msg)

    decoded = diff.stdout.decode("utf-8", errors="surrogateescape")
    return [entry for entry in decoded.split("\0") if entry]


def _quote_nix_attr(name: str) -> str:
    """Format a check attribute name as a Nix quoted selector component."""
    escaped = name.replace("\\", "\\\\").replace('"', '\\"').replace("${", "\\${")
    return f'"{escaped}"'


def _extract_runtime_checks(checks_data: dict[str, Any] | None, mode: str) -> dict[str, Any]:
    """Validate and return runtimeChecks, failing if any mapped rule key is stale.

    checks_data covers the groups that this job evaluated, so a mapped check may
    be absent from it, but not from the flake.
    """
    if checks_data is None:
        msg = f"checks JSON is required for mode {mode!r}"
        raise ValueError(msg)

    evaluated = checks_data.get("checks")
    if not isinstance(evaluated, dict) or not evaluated:
        msg = "checks JSON contains no checks"
        raise ValueError(msg)
    runtime_checks = checks_data.get("runtimeChecks")
    if not isinstance(runtime_checks, dict):
        msg = "checks JSON contains no runtimeChecks"
        raise ValueError(msg)  # noqa: TRY004

    mapped = set(RUNTIME_CHECK_RULES)
    stale = sorted(mapped - set(checks_data.get("allNames", ())))
    if stale:
        msg = f"RUNTIME_CHECK_RULES names checks missing from the flake: {', '.join(stale)}"
        raise ValueError(msg)
    not_runtime = sorted((mapped & set(evaluated)) - set(runtime_checks))
    if not_runtime:
        msg = f"RUNTIME_CHECK_RULES names non-runtime checks: {', '.join(not_runtime)}"
        raise ValueError(msg)
    return runtime_checks


def select_installables(scope: ScopePlan, checks_data: dict[str, Any] | None) -> list[str]:
    """Select nix build installables according to the computed scope plan."""
    mode = scope["mode"]
    if mode == "skip":
        return []

    if mode == "targeted":
        return [
            f"path:.#checks.{SYSTEM}.{_quote_nix_attr(name)}" for name in scope["targeted_checks"]
        ]

    runtime_checks = _extract_runtime_checks(checks_data, mode)

    if mode == "full":
        return [str(runtime_checks[name]) for name in sorted(runtime_checks)]

    if mode != "scoped":
        msg = f"unknown scope mode: {mode!r}"
        raise ValueError(msg)

    changed_files = scope["changed_files"]
    selected: list[str] = []
    for name in sorted(runtime_checks):
        target = str(runtime_checks[name])
        rules = RUNTIME_CHECK_RULES.get(name)
        if rules is None:
            print(
                f"check-compliance-scope: unmapped runtime check '{name}' included by default",
                file=sys.stderr,
            )
            selected.append(target)
        elif any(_matches_rule(path, rule) for path in changed_files for rule in rules):
            selected.append(target)
    return selected


def _cmd_plan(args: argparse.Namespace) -> int:
    """Execute the plan subcommand."""
    if args.changed_files_file is None:
        dead = find_dead_rule_paths()
        if dead:
            print(
                "check-compliance-scope: RUNTIME_CHECK_RULES names paths missing from"
                f" the tree: {', '.join(dead)}",
                file=sys.stderr,
            )
            return 1

    if args.event != "pull_request":
        plan: ScopePlan = {
            "mode": "full",
            "reason": f"event is {args.event}",
            "changed_files": [],
            "targeted_checks": [],
        }
    elif args.changed_files_file is not None:
        content = Path(args.changed_files_file).read_text(encoding="utf-8")
        plan = plan_scope(content.splitlines())
    else:
        try:
            changed = collect_git_changed_files(args.base_sha)
        except (OSError, RuntimeError, ValueError) as exc:
            print(
                f"check-compliance-scope: falling back to full mode ({exc})",
                file=sys.stderr,
            )
            plan = {
                "mode": "full",
                "reason": f"failed to determine diff: {exc}",
                "changed_files": [],
                "targeted_checks": [],
            }
        else:
            plan = plan_scope(changed)

    output_path = Path(args.output)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(plan, indent=2) + "\n", encoding="utf-8")

    if args.github_output is not None:
        gh_out = Path(args.github_output)
        with gh_out.open("a", encoding="utf-8") as handle:
            handle.write(f"mode={plan['mode']}\n")
    return 0


def _cmd_select(args: argparse.Namespace) -> int:
    """Execute the select subcommand."""
    scope: ScopePlan = json.loads(Path(args.scope).read_text(encoding="utf-8"))
    checks_data: dict[str, Any] | None = None
    if scope["mode"] in {"full", "scoped"}:
        if args.checks_json is None:
            print(
                f"check-compliance-scope: --checks-json is required for mode '{scope['mode']}'",
                file=sys.stderr,
            )
            return 1
        checks_path = Path(args.checks_json)
        if not checks_path.is_file():
            print(
                f"check-compliance-scope: checks JSON not found: {checks_path}",
                file=sys.stderr,
            )
            return 1
        checks_data = json.loads(checks_path.read_text(encoding="utf-8"))

    try:
        installables = select_installables(scope, checks_data)
    except ValueError as exc:
        print(f"check-compliance-scope: {exc}", file=sys.stderr)
        return 1

    for installable in installables:
        print(installable)
    return 0


def build_parser() -> argparse.ArgumentParser:
    """Build the CLI argument parser."""
    parser = argparse.ArgumentParser(
        description="Scope check-compliance evaluation and runtime checks for CI."
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    plan_parser = subparsers.add_parser("plan", help="Classify the CI compliance scope.")
    plan_parser.add_argument("--event", required=True, help="GitHub event name.")
    plan_parser.add_argument("--base-sha", default="", help="Pull request base commit SHA.")
    plan_parser.add_argument(
        "--changed-files-file",
        default=None,
        help="Optional newline-delimited changed file list instead of git diff.",
    )
    plan_parser.add_argument("--output", required=True, help="Output path for scope JSON.")
    plan_parser.add_argument(
        "--github-output",
        default=None,
        help="Optional GITHUB_OUTPUT file to append mode=<mode>.",
    )
    plan_parser.set_defaults(func=_cmd_plan)

    select_parser = subparsers.add_parser("select", help="Select runtime check installables.")
    select_parser.add_argument("--scope", required=True, help="Path to scope JSON.")
    select_parser.add_argument(
        "--checks-json",
        default=None,
        help="Path to compliance-checks.json (required for full/scoped modes).",
    )
    select_parser.set_defaults(func=_cmd_select)
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """Run the CLI entrypoint."""
    parser = build_parser()
    args = parser.parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())
