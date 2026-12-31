# shellcheck shell=bash
# modules/agents/antigravity-cli/checks.nix sets unpatched_agy, patched_agy and fake_gemini.
# shellcheck disable=SC2154
set -euo pipefail
fail() {
	echo "FAIL: $*" >&2; exit 1
}

prompt() {
	local agy="$1" dir="$TMPDIR/$2" server
	mkdir -p "$dir/home/.gemini/antigravity-cli" "$dir/workspace"
	printf '{"modelProvider":"gemini"}\n' >"$dir/home/.gemini/antigravity-cli/settings.json"
	: >"$dir/requests"
	(cd "$dir" && exec python3 -I "$fake_gemini") &
	server=$!
	for _ in $(seq 100); do
		[ -e "$dir/port" ] && break
		sleep 0.1
	done
	[ -e "$dir/port" ] || fail "$2: stand-in API did not start"
	(
		cd "$dir/workspace"
		HOME="$dir/home" GEMINI_API_KEY=stub \
			GOOGLE_GEMINI_BASE_URL="http://127.0.0.1:$(cat "$dir/port")" \
			timeout 60 "$agy" -p hi --log-file "$dir/log" </dev/null
	) >"$dir/out" 2>&1 || {
		cat "$dir/out" >&2
		fail "$2: prompt failed"
	}
	kill "$server"
	grep -q 'stub reply' "$dir/out" || {
		cat "$dir/out" >&2
		fail "$2: no reply"
	}
	jq -r '.body.systemInstruction.parts[]?.text // empty' "$dir/requests" >"$dir/system-prompt"
	[ -s "$dir/system-prompt" ] || fail "$2: no system prompt sent"
}

# The unpatched CLI ignores TEMPLATE_DATA_DIR, so a marker proves that a patch works.
prompt "$unpatched_agy" unpatched
! grep '@@template:' "$TMPDIR/unpatched/system-prompt" ||
	fail "unpatched: local templates already apply (test is blind)"

prompt "$patched_agy" patched
# work_efficiently applies only with the template_overrides patch.
for name in artifacts communication_style conversation_transcript guidelines \
	identity skills slash_commands work_efficiently; do
	grep -Fq "@@template:$name@@" "$TMPDIR/patched/system-prompt" ||
		fail "patched: system prompt lacks the local $name template"
done

echo "ok: agy prompt templates" >"$out"
