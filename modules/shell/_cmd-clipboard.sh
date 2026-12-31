# shellcheck shell=bash
# ccp <command> [args...] - run a command, show its output on the
# terminal, and copy "$ command\n<output>\n" to the X11 clipboard.
ccp() {
	if ! command -v xsel >/dev/null 2>&1; then
		printf 'ccp: xsel not found in PATH\n' >&2
		return 127
	fi
	if [ "$#" -eq 0 ]; then
		printf 'usage: ccp <command> [args...]\n' >&2
		return 2
	fi
	local _ccp_quoted="" _ccp_arg
	for _ccp_arg in "$@"; do
		if [ -z "$_ccp_quoted" ]; then
			_ccp_quoted=$(printf '%q' "$_ccp_arg")
		else
			_ccp_quoted="$_ccp_quoted $(printf '%q' "$_ccp_arg")"
		fi
	done
	# The subshell keeps the traps and pipefail setting local to ccp.
	(
		_ccp_out=$(mktemp -t ccp.XXXXXX) || exit 1
		trap 'command rm -f -- "$_ccp_out"' EXIT
		trap 'exit 130' INT TERM
		_ccp_had_pipefail=false
		if [[ -o pipefail ]]; then _ccp_had_pipefail=true; fi
		set -o pipefail
		{
			if [ "$_ccp_had_pipefail" = false ]; then set +o pipefail; fi
			printf '$ %s\n' "$_ccp_quoted"
			"$@"
		} 2>&1 | (
			# In { }, an interactive zsh would stop here after Ctrl+C.
			# tee ignores Ctrl+C, so that it takes what the command still prints. Another
			# Ctrl+C ends it, for a process in the background that keeps the pipe open.
			_ccp_interrupted=false
			trap 'if [ "$_ccp_interrupted" = true ]; then kill "$_ccp_tee" 2>/dev/null; fi; _ccp_interrupted=true' INT
			exec 3<&0
			tee -i "$_ccp_out" <&3 &
			_ccp_tee=$!
			# xsel stays in the background, so it must not keep the pipe open.
			exec 3<&-
			# Ctrl+C also ends wait, while tee goes on.
			while :; do
				_ccp_rc=0
				wait "$_ccp_tee" || _ccp_rc=$?
				kill -0 "$_ccp_tee" 2>/dev/null || break
			done
			# A reader such as head can close the pipe early, which ends tee with 141.
			case $_ccp_rc in
			0 | 130 | 141 | 143) ;;
			*)
				printf 'ccp: capture failed\n' >&2
				exit 1
				;;
			esac
			# The output is complete, so another Ctrl+C must not stop the copy. The limit
			# is for an X server that does not answer.
			trap '' INT
			timeout 10 xsel -ib <"$_ccp_out" >/dev/null || {
				printf 'ccp: clipboard write failed\n' >&2; exit 1
			}
		)
	)
}
