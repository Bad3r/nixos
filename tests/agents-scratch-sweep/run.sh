#!/usr/bin/env bash
set -euo pipefail

# Runs the daily sweep against a throwaway scratch root.
SCRATCH_ROOT=$(mktemp -d)
export SCRATCH_ROOT
trap 'chmod -R u+rwx "$SCRATCH_ROOT"; rm -r "$SCRATCH_ROOT"' EXIT
export HOME="$SCRATCH_ROOT/home"
sessions="$SCRATCH_ROOT/sessions"
output="$SCRATCH_ROOT/output"
mkdir -p "$HOME" "$sessions"/{idle,fresh,unreadable,partly-read}/work

fail() {
	printf 'FAIL: %s\n%s\n' "$*" "$(<"$output")" >&2
	exit 1
}

for name in idle fresh unreadable partly-read; do
	echo content >"$sessions/$name/work/file"
done
echo old >"$sessions/partly-read/file"
find "$sessions" -exec touch -d '8 days ago' {} +
for name in fresh unreadable; do
	touch "$sessions/$name/work/file"
done
chmod 000 "$sessions"/{unreadable,partly-read}/work
touch "$sessions/partly-read/file"

# The unreadable folder fails the run, but does not stop it.
if agents-scratch-sweep-test-subject >"$output" 2>&1; then fail 'an unreadable session folder went unreported'; fi

[[ ! -e $sessions/idle ]] || fail 'an idle session folder is left'
printf 'PASS an idle session folder goes to the trash\n'
[[ -e $sessions/fresh/work/file ]] || fail 'a session folder with a fresh file was trashed'
printf 'PASS a session folder with a fresh file stays\n'

[[ -d $sessions/unreadable ]] || fail 'a session folder that cannot be read was trashed'
grep -qF "keeping $sessions/unreadable: cannot tell" "$output" || fail 'the unreadable session folder is not named'
printf 'PASS a session folder that cannot be read stays and is reported\n'

[[ -d $sessions/partly-read ]] || fail 'a session folder with a fresh file beside an unreadable one was trashed'
if grep -qF "keeping $sessions/partly-read" "$output"; then fail 'a session folder in use was reported'; fi
printf 'PASS a session folder with a fresh file beside an unreadable one stays\n'

chmod 700 "$sessions/unreadable/work"
agents-scratch-sweep-test-subject >"$output" 2>&1 || fail 'the sweep fails without an unreadable folder'
printf 'PASS the next run succeeds once the folder can be read\n'
