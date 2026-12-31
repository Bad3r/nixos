# shellcheck shell=bash
# modules/shell/cmd-clipboard.nix sets ccp_script, the shell function under test,
# and ccp_test, the part that runs inside each shell.
# shellcheck disable=SC2154
set -euo pipefail
shopt -s nullglob

mkdir -p bin tmp
cat >bin/xsel <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${XSEL_FAIL:-0}" = 1 ]; then
  exit 1
fi
cat >"$CLIPBOARD_FILE"
# The real xsel also stays in the background, without its first three files.
sleep 30 </dev/null >/dev/null 2>&1 &
EOF
chmod +x bin/xsel

cat >bin/emit-and-fail <<'EOF'
#!/usr/bin/env bash
printf 'stdout-line\n'
printf 'stderr-line\n' >&2
exit 42
EOF
chmod +x bin/emit-and-fail

cat >bin/emit-and-wait <<'EOF'
#!/usr/bin/env bash
printf 'before the interrupt\n'
exec sleep 30
EOF
chmod +x bin/emit-and-wait

cat >bin/emit-on-interrupt <<'EOF'
#!/usr/bin/env bash
trap 'echo after the interrupt; exit 130' INT
printf 'before the interrupt\n'
while :; do sleep 0.1; done
EOF
chmod +x bin/emit-on-interrupt

# The background process keeps the pipe open and ignores Ctrl+C,
# so that it takes another one.
cat >bin/emit-and-leave <<'EOF'
#!/usr/bin/env bash
sleep 30 &
printf 'before the interrupt\n'
EOF
chmod +x bin/emit-and-leave

patchShebangs bin
export PATH="$PWD/bin:$PATH"
export TMPDIR="$PWD/tmp" ccp_script

for shell_bin in bash zsh; do
	export CLIPBOARD_FILE="$PWD/clip-$shell_bin.txt" shell_bin
	"$shell_bin" "$ccp_test"

	for run in emit-and-wait emit-on-interrupt emit-and-leave; do
		printf 'source %s\nccp %s\n' "$ccp_script" "$run" >interrupt.sh
		: >"$CLIPBOARD_FILE"
		: >interrupt.txt
		set -m
		"$shell_bin" interrupt.sh >interrupt.txt &
		set +m
		for _ in $(seq 100); do
			# tee writes to the terminal first, so look at its file.
			if grep -qs 'before the interrupt' "$TMPDIR"/ccp.* /dev/null; then break; fi
			sleep 0.1
		done
		SECONDS=0
		# Ctrl+C reaches the whole process group.
		kill -INT -- "-$!"
		while [ -n "$(jobs -r)" ] && [ "$SECONDS" -lt 20 ]; do
			sleep 1
			# Only this one takes another Ctrl+C. It can end before that.
			[ "$run" != emit-and-leave ] || kill -INT -- "-$!" 2>/dev/null || :
		done
		rc=0
		wait "$!" || rc=$?
		[ "$SECONDS" -lt 20 ] || {
			echo "$shell_bin: an interrupt did not end $run" >&2; exit 1
		}
		[ "$rc" -eq 130 ] || [ "$run" = emit-and-leave ] || {
			echo "$shell_bin: expected 130 after an interrupt, got $rc" >&2; exit 1
		}
		grep -qxF 'before the interrupt' "$CLIPBOARD_FILE" || {
			echo "$shell_bin: an interrupt of $run left the clipboard as it was" >&2; exit 1
		}
		[ "$run" != emit-on-interrupt ] || grep -qxF 'after the interrupt' "$CLIPBOARD_FILE" || {
			echo "$shell_bin: the output after an interrupt is not in the clipboard" >&2; exit 1
		}
	done

	leftovers=("$TMPDIR"/ccp.*)
	[ "${#leftovers[@]}" -eq 0 ] || {
		echo "$shell_bin: leaked temp files: ${leftovers[*]}" >&2
		exit 1
	}
done

touch "$out"
