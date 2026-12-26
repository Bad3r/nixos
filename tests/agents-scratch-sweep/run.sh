#!/usr/bin/env bash
set -euo pipefail

# Runs the daily sweep against a throwaway scratch root.
SCRATCH_ROOT=$(mktemp -d)
export SCRATCH_ROOT
socket_owner=
trap '[ -z "$socket_owner" ] || kill "$socket_owner"; chmod -R u+rwx "$SCRATCH_ROOT"; rm -r "$SCRATCH_ROOT"' EXIT
export HOME="$SCRATCH_ROOT/home"
sessions="$SCRATCH_ROOT/sessions"
output="$SCRATCH_ROOT/output"
harness="$sessions/.harness"
mkdir -p "$HOME" "$sessions"/{idle,fresh,unreadable,partly-read}/work \
	"$harness"/{idle,fresh,unreadable,partly-read}/work "$harness"/claude-1000/{project/session,bundled-skills/skill}

fail() {
	printf 'FAIL: %s\n%s\n' "$*" "$(<"$output")" >&2
	exit 1
}

mkdir "$harness"/{open-socket,dead-socket}
cat >"$SCRATCH_ROOT/bind.py" <<'PY'
import os, socket, sys, time

# The relative path stays under the length limit of socket paths.
os.chdir(sys.argv[1])
server = socket.socket(socket.AF_UNIX)
server.bind(sys.argv[2])
if sys.argv[3:] == ["stay"]:
    print("bound", flush=True)
    time.sleep(600)
PY
python3 "$SCRATCH_ROOT/bind.py" "$harness/dead-socket" dead.sock
exec {bound}< <(exec python3 "$SCRATCH_ROOT/bind.py" "$harness/open-socket" open.sock stay)
socket_owner=$!
read -r -u "$bound" _

for name in idle fresh unreadable partly-read; do
	echo content >"$sessions/$name/work/file"
done
echo old >"$sessions/partly-read/file"
for dir in "$harness"/{idle,fresh,unreadable}/work "$harness"/claude-1000/{project/session,bundled-skills/skill}; do
	echo content >"$dir/file"
done
find "$sessions" -exec touch -d '8 days ago' {} +
mkdir -p "$HOME/.claude/sessions" "$harness/claude-1000/project/live-session"
printf '{"pid": %d, "sessionId": "live-session"}\n' "$$" >"$HOME/.claude/sessions/$$.json"
touch -d '8 days ago' "$harness/claude-1000/project/live-session"
for name in fresh unreadable; do
	touch "$sessions/$name/work/file"
done
touch "$harness/fresh/work/file"
touch -d '8 days ago' "$harness/claude-1a2b-cwd"
mkdir "$harness/read-only"
touch -d '8 days ago' "$harness/read-only"
chmod 555 "$harness/read-only"
chmod 000 "$sessions"/{unreadable,partly-read}/work "$harness"/{unreadable,partly-read}/work
touch "$harness/partly-read/file"
touch "$sessions/partly-read/file"

# The unreadable folder fails the run, but does not stop it.
if agents-scratch-sweep-test-subject >"$output" 2>&1; then fail 'an unreadable session folder went unreported'; fi

[[ ! -e $sessions/idle ]] || fail 'an idle session folder is left'
trashed=("$SCRATCH_ROOT/.Trash-$UID"/files/idle.*/work)
[[ -d ${trashed[0]} ]] || fail 'the idle session folder is not in the trash of the scratch root'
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
[[ ! -e $harness/read-only ]] || fail 'an idle read-only folder is left'
[[ ! -e $harness/claude-1a2b-cwd ]] || fail 'an idle file named like a Claude folder is left'
[[ ! -e $harness/claude-1000/project/session ]] || fail 'an idle scratchpad is left'
printf 'PASS idle harness temp goes to the trash\n'
[[ -e $harness/claude-1000/project/live-session ]] || fail 'the idle scratchpad of a running session was trashed'
printf 'PASS the idle scratchpad of a running session stays\n'
[[ ! -e $harness/dead-socket ]] || fail 'idle harness temp with a socket that no process has open is left'
[[ -e $harness/open-socket/open.sock ]] || fail 'idle harness temp with an open socket was trashed'
printf 'PASS an open socket keeps idle harness temp, a dead one does not\n'
[[ -e $harness/fresh/work/file ]] || fail 'harness temp with a fresh file was trashed'
[[ -e $harness/claude-1000/bundled-skills/skill/file ]] || fail 'shared Claude files were trashed'
printf 'PASS harness temp in use and shared Claude files stay\n'
[[ -d $harness/unreadable ]] || fail 'harness temp that cannot be read was trashed'
grep -qF "keeping $harness/unreadable: cannot tell" "$output" || fail 'the unreadable harness temp is not named'
printf 'PASS harness temp that cannot be read stays and is reported\n'

chmod 700 "$sessions/unreadable/work" "$harness/unreadable/work"
# $harness/partly-read stays unreadable below a fresh file, which must not fail the run.
agents-scratch-sweep-test-subject >"$output" 2>&1 || fail 'the sweep fails without an unreadable folder'
printf 'PASS the next run succeeds once the folder can be read\n'

mkdir "$sessions/idle"
touch -d '8 days ago' "$sessions/idle"
for content in '{' '' '{"pid": 1}'; do
	printf '%s' "$content" >"$HOME/.claude/sessions/$$.json"
	if agents-scratch-sweep-test-subject >"$output" 2>&1; then fail 'an unreadable file of a running session went unreported'; fi
	grep -qF "$$.json does not name the running session" "$output" || fail 'the unreadable session file is not named'
	[[ -d $sessions/idle && -d $harness/claude-1000/project/live-session ]] ||
		fail 'a folder was trashed although a running session is unknown'
done
printf 'PASS nothing is swept while the file of a running session cannot be read\n'
# No process has the first ID, and the second one belongs to a later process.
mv "$HOME/.claude/sessions/$$.json" "$HOME/.claude/sessions/99999999.json"
touch -d '1 day ago' "$HOME/.claude/sessions/$$.json"
agents-scratch-sweep-test-subject >"$output" 2>&1 || fail 'an unreadable file of an ended session fails the sweep'
[[ ! -e $sessions/idle ]] || fail 'an unreadable file of an ended session stops the sweep'
printf 'PASS an unreadable file of an ended session is ignored\n'

chmod 000 "$harness/claude-1000"
if agents-scratch-sweep-test-subject >"$output" 2>&1; then fail 'an unreadable Claude temp folder went unreported'; fi
printf 'PASS a Claude temp folder that cannot be listed fails the run\n'

chmod 700 "$harness/claude-1000"
mkdir -p "$SCRATCH_ROOT/elsewhere"/{folder,claude-1000/project/session}
touch -d '8 days ago' "$SCRATCH_ROOT/elsewhere"/{folder,claude-1000/project/session}
mv "$harness" "$SCRATCH_ROOT/moved-harness"
ln -s "$SCRATCH_ROOT/elsewhere" "$harness"
if agents-scratch-sweep-test-subject >"$output" 2>&1; then fail 'a symlink in place of the harness temp folder went unreported'; fi
[[ -d $SCRATCH_ROOT/elsewhere/claude-1000/project/session ]] || fail 'the sweep followed the harness symlink out of the scratch root'
printf 'PASS a symlink in place of the harness temp folder is not followed\n'

mv "$sessions" "$SCRATCH_ROOT/moved"
ln -s "$SCRATCH_ROOT/elsewhere" "$sessions"
if agents-scratch-sweep-test-subject >"$output" 2>&1; then fail 'a symlink in place of the sessions folder went unreported'; fi
[[ -d $SCRATCH_ROOT/elsewhere/folder ]] || fail 'the sweep followed a symlink out of the scratch root'
printf 'PASS a symlink in place of the sessions folder is not followed\n'
