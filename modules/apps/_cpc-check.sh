# shellcheck shell=bash
# Checks in bash and zsh that cpc returns the status of the command, and that it
# still copies the output after Ctrl+C. The argument is the path of _cpc.sh.
set -euo pipefail

export CLIPBOARD_FILE=$PWD/clipboard TMPDIR=$PWD/tmp
mkdir -p "$TMPDIR"
{
	printf '#!%s\n' "$BASH"
	# shellcheck disable=SC2016
	printf 'cat >"$CLIPBOARD_FILE"\n'
	# The real xsel also stays in the background, without its first three files.
	printf 'sleep 30 </dev/null >/dev/null 2>&1 &\n'
} >xsel
chmod +x xsel

fail() {
	printf '%s: %s\n' "$shell" "$1" >&2
	exit 1
}

for shell in bash zsh; do
	printf '_cpc_xsel=%q\nset -o noclobber\nsource %q\n' "$PWD/xsel" "$1" >init.sh

	printf 'source ./init.sh\ncpc sh -c "echo output; exit 42"\n' >status.sh
	rc=0
	"$shell" status.sh >/dev/null || rc=$?
	[ "$rc" -eq 42 ] || fail "expected 42, got $rc"
	grep -qxF output "$CLIPBOARD_FILE" || fail 'the output is not in the clipboard'

	printf 'set -e -o pipefail\nsource ./init.sh\ncpc true\necho reached\n' >strict.sh
	[ "$("$shell" strict.sh)" = reached ] || fail 'cpc fails with errexit and pipefail'

	printf 'source ./init.sh\ncpc seq 200000 | head -n 1\n' >closed.sh
	SECONDS=0
	"$shell" closed.sh >/dev/null || fail 'cpc fails when its reader stops early'
	[ "$SECONDS" -lt 20 ] || fail 'cpc hangs when its reader stops early'

	# The first command prints its last line after Ctrl+C. The second leaves a
	# process that holds the pipe open, which takes another Ctrl+C.
	for run in 'trap "echo last line; exit 3" INT; echo before the interrupt; while :; do sleep 0.1; done' \
		'sleep 30 & echo last line; echo before the interrupt'; do
		printf '%s\n' "$run" >command.sh
		printf 'source ./init.sh\ncpc bash ./command.sh\n' >interrupt.sh
		: >"$CLIPBOARD_FILE"
		: >shown
		set -m
		"$shell" interrupt.sh >shown 2>&1 &
		set +m
		for _ in $(seq 100); do
			# tee writes to the terminal first, so look at its file.
			if grep -qs 'before the interrupt' "$TMPDIR"/cpc.*/out; then break; fi
			sleep 0.1
		done
		SECONDS=0
		# Ctrl+C reaches the whole process group.
		kill -INT -- "-$!"
		while [ -n "$(jobs -r)" ] && [ "$SECONDS" -lt 20 ]; do
			sleep 1
			# Only the second one takes another Ctrl+C. It can end before that.
			case $run in
			sleep*) kill -INT -- "-$!" 2>/dev/null || : ;;
			esac
		done
		[ "$SECONDS" -lt 20 ] || fail 'an interrupt did not end cpc'
		rc=0
		wait "$!" || rc=$?
		[ "$rc" -ne 0 ] || fail 'an interrupt returned 0'
		if grep -e 'file exists' -e 'cannot overwrite' shown; then fail 'another Ctrl+C prints an error'; fi
		grep -qxF 'before the interrupt' "$CLIPBOARD_FILE" || fail 'an interrupt left the clipboard as it was'
		grep -qxF 'last line' "$CLIPBOARD_FILE" || fail 'the output after an interrupt is not in the clipboard'
	done
	[ -z "$(ls -A "$TMPDIR")" ] || fail 'temporary files are left'
done
