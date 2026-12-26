#!/usr/bin/env bash
set -euo pipefail

# Runs the daily sweep against a throwaway scratch root.
SCRATCH_ROOT=$(mktemp -d)
export SCRATCH_ROOT
trap 'chmod -R u+rwx "$SCRATCH_ROOT"; rm -r "$SCRATCH_ROOT"' EXIT
export HOME="$SCRATCH_ROOT/home"
sessions="$SCRATCH_ROOT/sessions"
output="$SCRATCH_ROOT/output"
harness="$sessions/.harness"
mkdir -p "$HOME" "$sessions"/{idle,fresh,unreadable,partly-read}/work \
	"$harness"/{idle,fresh,unreadable}/work "$harness"/claude-1000/{project/session,bundled-skills/skill}

fail() {
	printf 'FAIL: %s\n%s\n' "$*" "$(<"$output")" >&2
	exit 1
}

for name in idle fresh unreadable partly-read; do
	echo content >"$sessions/$name/work/file"
done
echo old >"$sessions/partly-read/file"
for dir in "$harness"/{idle,fresh,unreadable}/work "$harness"/claude-1000/{project/session,bundled-skills/skill}; do
	echo content >"$dir/file"
done
find "$sessions" -exec touch -d '8 days ago' {} +
for name in fresh unreadable; do
	touch "$sessions/$name/work/file"
done
touch "$harness/fresh/work/file"
touch -d '8 days ago' "$harness/claude-1a2b-cwd"
chmod 000 "$sessions"/{unreadable,partly-read}/work "$harness/unreadable/work"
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

[[ ! -e $harness/idle ]] || fail 'an idle harness temp folder is left'
[[ ! -e $harness/claude-1a2b-cwd ]] || fail 'an idle file named like a Claude folder is left'
[[ ! -e $harness/claude-1000/project/session ]] || fail 'an idle scratchpad is left'
printf 'PASS idle harness temp goes to the trash\n'
[[ -e $harness/fresh/work/file ]] || fail 'harness temp with a fresh file was trashed'
[[ -e $harness/claude-1000/bundled-skills/skill/file ]] || fail 'shared Claude files were trashed'
printf 'PASS harness temp in use and shared Claude files stay\n'
[[ -d $harness/unreadable ]] || fail 'harness temp that cannot be read was trashed'
grep -qF "keeping $harness/unreadable: cannot tell" "$output" || fail 'the unreadable harness temp is not named'
printf 'PASS harness temp that cannot be read stays and is reported\n'

chmod 700 "$sessions/unreadable/work" "$harness/unreadable/work"
agents-scratch-sweep-test-subject >"$output" 2>&1 || fail 'the sweep fails without an unreadable folder'
printf 'PASS the next run succeeds once the folder can be read\n'

chmod 000 "$harness/claude-1000"
if agents-scratch-sweep-test-subject >"$output" 2>&1; then fail 'an unreadable Claude temp folder went unreported'; fi
printf 'PASS a Claude temp folder that cannot be listed fails the run\n'
