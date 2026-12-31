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
			# Ctrl+C ends the first tee, and the handler keeps this side alive. The second
			# tee takes what the command still prints, until another Ctrl+C.
			# In { }, an interactive zsh would stop here after Ctrl+C.
			_ccp_interrupted=false
			trap '_ccp_interrupted=true' INT
			# A reader such as head can close the pipe early, which ends tee with 141.
			tee "$_ccp_out" || case $? in
			130 | 141) ;;
			*)
				printf 'ccp: capture failed\n' >&2
				exit 1
				;;
			esac
			if [ "$_ccp_interrupted" = true ]; then tee -a "$_ccp_out" || :; fi
			# The output is complete, so another Ctrl+C must not stop the copy.
			trap '' INT
			xsel -ib <"$_ccp_out" >/dev/null || {
				printf 'ccp: clipboard write failed\n' >&2; exit 1
			}
		)
	)
}
