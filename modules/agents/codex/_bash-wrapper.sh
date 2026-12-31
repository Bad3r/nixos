# shellcheck shell=bash
# _exec-policy.nix sets the shell options, direnvBin, realBash, rmShimPath and shimsDir,
# and in front of this the TMPDIR of the session.
# The single-quoted part is the script of the inner bash.
# shellcheck disable=SC2016,SC2154
# Only `rm` and `rip` live in this dir, so prepending shadows nothing else; on
# PATH so both are shimmed for every shell invocation form, not just -c below.
export PATH="$shimsDir"${PATH:+:$PATH}

restoreCodexShellEnv() {
	if [ -n "${CODEX_ORIGINAL_LD_PRELOAD-}" ]; then
		export LD_PRELOAD="$CODEX_ORIGINAL_LD_PRELOAD"
	else
		unset LD_PRELOAD
	fi
	unset CODEX_ORIGINAL_LD_PRELOAD NSS_WRAPPER_PASSWD NSS_WRAPPER_GROUP
}

if [ "$#" -ge 2 ] && { [ "$1" = "-c" ] || [ "$1" = "-lc" ]; }; then
	shellFlag="$1"
	wrappedCommand="$2"
	shift 2

	export CODEX_WRAPPED_COMMAND="$wrappedCommand"
	restoreCodexShellEnv
	exec "$realBash" "$shellFlag" '
    # Mirror interactive direnv behavior for Codex non-interactive shell commands.
    if direnvExports="$("'"$direnvBin"'" export bash 2>/dev/null)"; then
      eval "$direnvExports"
    fi
    # direnv (e.g. nix-direnv use-flake) can prepend dev-shell bins and
    # push the shim down PATH; re-prepend it so command rm, find -exec rm,
    # xargs rm, and nested shells resolve the shim, not coreutils rm.
    export PATH="'"$shimsDir"'"${PATH:+:$PATH}
    rm() {
      "'"$rmShimPath"'" "$@"
    }
    eval "$CODEX_WRAPPED_COMMAND"
  ' "$@"
fi

restoreCodexShellEnv
exec "$realBash" "$@"
