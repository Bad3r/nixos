# shellcheck shell=bash
# Usage: scratch-guard-tmpdir-test.sh <agent-scratch-guard> <scratch dir>
# Runs a copy of the guard whose scratch dir is under the working directory, so
# the dirs it creates and the writes it suggests can be tried for real.
set -euo pipefail

guard="$1"
guardScratch="$2"
id=0123abcd-0000-4000-8000-000000000000

# Each case gets its own scratch dir, which the caller creates.
use() {
	mode="$1"
	scratch="$PWD/tmpdir-test/$2/scratch"
	session="$scratch/sessions/$id"
	mkdir -p "${scratch%/*}"
	sed "s#$guardScratch#$scratch#g" "$guard" >"${scratch%/*}/guard"
}

fail() {
	echo "FAIL ($mode): $*" >&2
	exit 1
}

# Prints the deny reason, or nothing when the call is allowed.
reason() {
	local env=(CLAUDE_PROJECT_DIR=/repo)
	case "$mode" in
	set) env+=("TMPDIR=$scratch") ;;
	other) env+=("TMPDIR=/var/tmp") ;;
	esac
	env -u TMPDIR "${env[@]}" bash "${scratch%/*}/guard" <<<"$1" |
		jq -r '.hookSpecificOutput.permissionDecisionReason // empty'
}

bash_call() {
	jq -n --arg id "$id" --arg c "$1" \
		'{session_id: $id, cwd: "/repo", tool_name: "Bash", tool_input: {command: $c}}'
}

write_call() {
	jq -n --arg id "$id" --arg p "$1" \
		'{session_id: $id, cwd: "/repo", tool_name: "Write", tool_input: {file_path: $p, content: "x"}}'
}

for mode in unset set other; do
	use "$mode" "$mode"
	mkdir "$scratch"
	# Claude Code's own scratchpad, the write the desktop app's sessions try first.
	got="$(reason "$(write_call "/tmp/claude-1000/-repo/$id/scratchpad/a.txt")")"
	path="$(sed -nE 's/.* Write to ([^ ]+) instead\..*/\1/p' <<<"$got")"
	[[ $path == "$session"/* ]] || fail "suggested '$path', not a path in the session dir"
	[ -d "$session" ] || fail "the suggested session dir was not created"
	[ -z "$(reason "$(write_call "$path")")" ] || fail "the suggested path is denied"

	# shellcheck disable=SC2016 # The commands are data; $TMPDIR must stay literal.
	for command in 'echo x > /tmp/a' "echo x > $scratch/a" "mkdir $scratch/tmp" \
		"tar -xf a.tar -C $scratch"; do
		got="$(reason "$(bash_call "$command")")"
		[[ $got == *"$session"* ]] || [ "$mode" = set ] || fail "no session dir named for: $command"
		case "$mode" in
		set) [[ $got == *'$TMPDIR'* ]] || fail "TMPDIR not named for: $command" ;;
		*) [[ $got != *'$TMPDIR'* ]] || fail "TMPDIR named for: $command" ;;
		esac
	done
	[ -z "$(reason "$(bash_call "echo x > $session/a")")" ] || fail "a session dir write is denied"

	# Only an unset TMPDIR sends these to /.
	# shellcheck disable=SC2016
	for command in 'echo x > "$TMPDIR/a"' 'cp a "$TMPDIR"/' 'mkdir -p ${TMPDIR}/b' \
		'TMPDIR=/var/tmp/x touch "$TMPDIR/a"' 'env TMPDIR=/var/tmp/x touch "$TMPDIR/a"' \
		'sbx cp n:/etc/hosts "$TMPDIR/a"' 'sbx run nixos --out /r --to "$TMPDIR/topic" -- true' \
		'ssh -E "$TMPDIR/ssh.log" h true' $'cat > f <<EOF\n$TMPDIR/a\nEOF' \
		$'cat <<<\'x\'\necho x > "$TMPDIR/a"' $'cat > f <<\'EOF\'\nx\nEOF\ncp f "$TMPDIR/a"' \
		$'echo "it\'s"; cp a "$TMPDIR/a"; echo "it\'s"'; do
		got="$(reason "$(bash_call "$command")")"
		if [ "$mode" = unset ]; then
			[[ $got == *"Use $session instead"* ]] || fail "allowed a write to /: $command"
		else
			[ -z "$got" ] || fail "denied: $command"
		fi
	done
	# shellcheck disable=SC2016
	for command in "grep -r '\$TMPDIR/' src" 'export TMPDIR=/var/tmp/x; echo x > "$TMPDIR/a"' \
		'echo x > "${TMPDIR:-/var/tmp}/a"' 'mktemp -p "$TMPDIR"' 'echo "\$TMPDIR/a"' \
		'TMPDIR="$(mktemp -d)" && echo x > "$TMPDIR/a"' $'TMPDIR=/var/tmp/x\necho x > "$TMPDIR/a"' \
		"TMPDIR=/var/tmp/x sh -c 'echo x > \"\$TMPDIR/a\"'" \
		"sbx exec n -- sh -c 'echo x > \"\$TMPDIR/a\"'" 'ls # "$TMPDIR/a"' \
		$'git commit -m \'fix: x\n\nA write to "$TMPDIR/x" failed.\'' \
		$'git commit -m "$(cat <<\'EOF\'\nIt isn\'t $TMPDIR/x.\nEOF\n)"' \
		$'echo "don\'t"; grep \'$TMPDIR/\' f'; do
		[ -z "$(reason "$(bash_call "$command")")" ] || fail "denied: $command"
	done
done

# With the scratch volume unmounted, a denial must not create the dir.
use unset unmounted
[ -n "$(reason "$(write_call /tmp/a)")" ] || fail "a /tmp write is allowed without the scratch dir"
[ ! -e "$scratch" ] || fail "created the scratch dir"
