# shellcheck shell=bash
# _launcher.nix sets the shell options, direnvBin, realBash and rmShimDir, and in
# front of this restores the caller's environment and sets the TMPDIR of the session.
# The single-quoted part is the script of the inner bash.
# shellcheck disable=SC2016,SC2154
# Only `rm` lives in this dir, so prepending shadows nothing else; on PATH so
# bare `rm` is shimmed for every shell invocation form, not just -c below.
export PATH="$rmShimDir"${PATH:+:$PATH}

# settings.json names the harness temp dir even while its volume is not mounted.
if [ ! -d "${TMPDIR:-/tmp}" ] || [ ! -w "${TMPDIR:-/tmp}" ]; then
	export TMPDIR=/tmp
fi

# Claude Code runs its shell tool as `bash [OPTS] <command> [ARG...]`. OPTS is
# any order/mix of short flags (-c, -l, -i, or bundles like -lc) and long
# flags; newer Claude Code passes login as a separate flag, e.g.
# `-c -l <command>`, so the command is not always $2. Scan past every option
# word to find the first operand. A short flag bundle containing `c` selects
# command mode; long flags (--login, --norc) never do, even when they contain
# a "c". Non-command invocations (interactive/login shell, no `-c`) are exec'd
# through untouched.
originalArgs=("$@")
options=()
haveCommand=0
while [ "$#" -gt 0 ]; do
	case "$1" in
	--)
		options+=("$1")
		shift
		break
		;;
	--*)
		options+=("$1")
		shift
		;;
	-*c*)
		haveCommand=1
		options+=("$1")
		shift
		;;
	-?*)
		options+=("$1")
		shift
		;;
	*)
		break
		;;
	esac
done

if [ "$haveCommand" -eq 1 ] && [ "$#" -ge 1 ]; then
	export CLAUDE_WRAPPED_COMMAND="$1"
	shift

	exec "$realBash" "${options[@]}" '
    # Load direnv as an interactive shell would.
    if direnvExports="$("'"$direnvBin"'" export bash 2>/dev/null)"; then
      eval "$direnvExports"
    fi
    # direnv (e.g. nix-direnv use-flake) can prepend dev-shell bins and
    # push the shim down PATH; re-prepend it so command rm, find -exec rm,
    # xargs rm, and nested shells resolve the shim, not coreutils rm.
    export PATH="'"$rmShimDir"'"${PATH:+:$PATH}
    rm() {
      "'"$rmShimDir/rm"'" "$@"
    }
    eval "$CLAUDE_WRAPPED_COMMAND"
  ' "$@"
fi

exec "$realBash" "${originalArgs[@]}"
