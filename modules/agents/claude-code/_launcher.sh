# shellcheck shell=bash
# _launcher.nix sets harnessTmp, rmShimDir, controlledBash, launcher and target. In front
# of this it also exports the variables of _env.nix and starts the local filter.
# shellcheck disable=SC2154
# Leading launcher-only flags for per-session observer control. Stop
# at the first non-matching argument so `--` and Claude Code option values
# pass through untouched.
while [ "$#" -gt 0 ]; do
	case "$1" in
	--observer)
		export CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=1
		shift
		;;
	--no-observer)
		export CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=0
		shift
		;;
	*)
		break
		;;
	esac
done

export TMPDIR="$harnessTmp"
mkdir -p "$TMPDIR"

# Covers Claude itself and any fallback shell (if CLAUDE_CODE_SHELL is
# rejected); the controlled bash re-asserts the same prepend.
export PATH="$rmShimDir"${PATH:+:$PATH}

export CLAUDE_CODE_SHELL="$controlledBash"

# tmux and iTerm2 teammates start through this launcher instead of the bare
# binary, which would skip everything above. A manual override is kept.
if [ -z "${CLAUDE_CODE_TEAMMATE_COMMAND-}" ]; then
	export CLAUDE_CODE_TEAMMATE_COMMAND="$launcher"
fi

if [ ! -x "$target" ]; then
	echo "claude-wrapper: ERROR: Claude Code binary not found or not executable at $target" >&2
	exit 127
fi

exec "$target" "$@"
