# shellcheck shell=bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "$root"

# prek 0.6+ registers pre-commit and pre-push via Git config
# (hook.prek-managed-pre-commit and hook.prek-managed-pre-push).
# Only state consumed by the in-flight commit or push hooks forces a
# retry. Auxiliary hooks such as post-checkout are refreshed by
# the same sync but never participate in the current commit. The
# fallback config in the shared hooks directory is left out: another
# worktree may have written it last, and it is only used while the
# local config is missing, which the first target detects.
targets=(
	"file:$root/scripts/hooks/pre-commit-config.yaml"
	"hook:pre-commit"
	"hook:pre-push"
)

target_digest() {
	case "$1" in
	file:*)
		local path="${1#file:}"
		if [ -e "$path" ]; then
			sha256sum "$path" | cut -d' ' -f1
		else
			echo absent
		fi
		;;
	hook:*)
		local stage="${1#hook:}"
		{
			printf 'event:\n'
			git config --get-all "hook.prek-managed-$stage.event" 2>/dev/null || printf 'absent\n'
			printf 'command:\n'
			git config --get "hook.prek-managed-$stage.command" 2>/dev/null || printf 'absent\n'
		} | sha256sum | cut -d' ' -f1
		;;
	*)
		echo "pre-commit-config-sync: unknown target kind: $1" >&2
		exit 1
		;;
	esac
}

target_label() {
	case "$1" in
	file:*)
		printf '%s\n' "${1#file:}"
		;;
	hook:*)
		printf 'git config hook.prek-managed-%s\n' "${1#hook:}"
		;;
	*)
		printf '%s\n' "$1"
		;;
	esac
}

declare -a before=()
for target in "${targets[@]}"; do
	before+=("$(target_digest "$target")")
done

# Re-entering the devshell runs the full existing sync pipeline:
# the git-hooks.nix installation script, then
# scripts/hooks/sync-pre-commit-hooks.sh and
# scripts/hooks/install-git-hooks.sh from the shellHook.
sync_log=$(mktemp -t pre-commit-config-sync.XXXXXX)
# Features are passed explicitly so the hook does not depend on
# the invoking host's nix.conf feature list. nix develop ignores
# failures in the shellHook, so the two scripts run once more for
# their exit status.
sync_hooks() {
	nix develop --extra-experimental-features 'nix-command flakes pipe-operators' \
		--accept-flake-config --offline . -c true &&
		scripts/hooks/sync-pre-commit-hooks.sh &&
		scripts/hooks/install-git-hooks.sh
}
if ! sync_hooks >"$sync_log" 2>&1; then
	{
		echo "pre-commit-config-sync: offline hook sync failed."
		echo "If updated inputs or tools are missing from the local store, realize them once with network access:"
		echo "  nix develop --accept-flake-config -c true"
		echo "then retry the commit."
		echo "If Nix failed to fetch the secrets submodule, run: git submodule update --init secrets"
		echo "--- sync output (tail; full log: $sync_log) ---"
		tail -n 40 "$sync_log"
	} >&2
	exit 1
fi
rm -f "$sync_log"

changed=0
for i in "${!targets[@]}"; do
	if [ "$(target_digest "${targets[$i]}")" != "${before[$i]}" ]; then
		if [ "$changed" -eq 0 ]; then
			echo "pre-commit-config-sync: generated hook state was stale for this commit:" >&2
		fi
		changed=1
		echo "  refreshed: $(target_label "${targets[$i]}")" >&2
	fi
done

# The running pre-commit process already parsed the old config,
# so continuing would validate this commit against stale hooks.
if [ "$changed" -ne 0 ]; then
	echo "hooks were refreshed; retry commit." >&2
	exit 1
fi
