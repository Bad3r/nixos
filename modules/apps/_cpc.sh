# shellcheck shell=bash
# The Nix module sets _cpc_xsel. zsh also reads this file.
# shellcheck disable=SC2154
# cpc: run a command, tee output to the terminal, and copy a tagged
# <command>/<output> record to the X CLIPBOARD selection via xsel.
cpc() {
	if [ "$#" -eq 0 ]; then
		printf 'cpc: usage: cpc <command> [args...]\n' >&2
		return 64
	fi

	# Reconstruct a shell-safe representation of the invocation so the
	# recorded <command> round-trips through the shell. Both bash and
	# zsh implement %q in their builtin printf.
	local cmd_str
	cmd_str=$(printf '%q ' "$@")
	cmd_str=${cmd_str% }

	# Run the capture inside a subshell so an EXIT trap clears the
	# temp directory even when the user interrupts the function with
	# SIGINT, SIGTERM, or SIGHUP. INT/TERM/HUP simply exit, which
	# then fires EXIT and removes the directory. The trap is
	# installed before `mktemp` and guarded with `[ -n "$tmp_dir" ]`
	# so an early signal cannot leak the directory between mktemp's
	# creation and assignment.
	(
		tmp_dir=""
		trap '[ -n "$tmp_dir" ] && command rm -rf -- "$tmp_dir"' EXIT
		trap 'exit 130' INT
		trap 'exit' TERM HUP

		tmp_dir=$(mktemp -d --tmpdir cpc.XXXXXX) || exit 1

		# Inner subshell captures the command's exit code into rc; tee
		# mirrors combined stdout+stderr to the terminal (live) and
		# into out (for the clipboard payload). Sudo password prompts
		# go to /dev/tty and bypass this pipe, so they are never
		# captured.
		(
			"$@" 2>&1
			printf '%s\n' "$?" >"$tmp_dir/rc"
		) | (
			# tee ignores Ctrl+C, so that it takes what the command still prints. Another
			# Ctrl+C ends it, for a process in the background that keeps the pipe open.
			trap 'if [ -e "$tmp_dir/interrupted" ]; then kill "$tee_pid" 2>/dev/null; fi; : >|"$tmp_dir/interrupted"' INT
			exec 3<&0
			tee -i "$tmp_dir/out" <&3 &
			tee_pid=$!
			# xsel stays in the background, so it must not keep the pipe open.
			exec 3<&-
			# Ctrl+C also ends wait, while tee goes on.
			while :; do
				wait "$tee_pid" || :
				kill -0 "$tee_pid" 2>/dev/null || break
			done
			# The output is complete, so another Ctrl+C must not stop the copy. The limit
			# is for an X server that does not answer.
			trap '' INT

			{
				printf '<command>%s</command>\n<output>\n' "$cmd_str"
				cat "$tmp_dir/out"
				printf '</output>\n'
			} | timeout 10 "$_cpc_xsel" --clipboard --input
			local xsel_rc=$?
			if [ "$xsel_rc" -ne 0 ]; then
				printf 'cpc: xsel exited %s; clipboard not updated\n' \
					"$xsel_rc" >&2
			fi
		)

		local rc=1
		if [ -s "$tmp_dir/rc" ]; then
			rc=$(cat "$tmp_dir/rc")
		elif [ -e "$tmp_dir/interrupted" ]; then
			rc=130
		fi
		exit "$rc"
	)
}
