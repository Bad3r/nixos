# shellcheck shell=bash
# Sourced by build.sh and scripts/cache-coverage.sh. Not executable on its own.
#
# One copy of "which reference does this tree get". build.sh derives three
# things from it, the installable it builds, the notice that explains the
# missing system.configurationRevision, and the gate on the secrets guard, and
# scripts/cache-coverage.sh has to reach the same answer or it measures a tree
# the build would not build. Hand-kept copies already drifted once: before
# 65e8afbe the report hardcoded path: and copied unguarded on every run, and the
# repair was a special case in build.sh that a second repair then deleted.

# flake_path_ref_reason ALLOW_DIRTY
#
# Prints "allow-dirty" when the tree needs a path: reference, and nothing when
# the bare ref stays. The reason is printed rather than returned as a status so
# the notice can name it.
#
# path: is what makes untracked files reachable, which git+file ignores.
# Elsewhere the bare ref stays, linked worktrees included: CppNix fetches those
# as git+file with their submodules. path: dumps the tree unfiltered, so a
# primary checkout would copy the whole .git directory into the store and lose
# self.rev with it.
flake_path_ref_reason() {
	local allow_dirty="$1"
	if [[ ${allow_dirty} == "true" || ${allow_dirty} == "1" ]]; then
		printf 'allow-dirty'
	fi
}
