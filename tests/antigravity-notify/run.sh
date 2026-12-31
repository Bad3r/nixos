# shellcheck shell=bash
# modules/agents/hooks/antigravity-notify.nix sets package (the hook) and filter (its jq program).
# shellcheck disable=SC2016,SC2154
set -euo pipefail
# Builds the hook itself, which runs ShellCheck on its script.
[ -x "$package"/bin/antigravity-notify ]
stop() { jq -nc "{conversationId: \"c1\", rootConversationId: \"c1\", cwd: \"/w/r\", terminationReason: \"NO_TOOL_CALL\"} + $1"; }
expect() {
	got=$(jq -r -f "$filter" <(stop "$1") <(printf '%s\n' "$2"))
	if [ "$got" != "$3" ]; then
		printf 'FAIL: %s with %s: expected %s, got %s\n' "$1" "$2" "$3" "$got" >&2
		exit 1
	fi
}
turn='[{"type":"USER_INPUT","content":"a"},{"type":"PLANNER_RESPONSE","content":"old"},{"type":"USER_INPUT","content":"b"},{"type":"GENERIC","content":"x"},{"type":"PLANNER_RESPONSE","content":"\n\nDone <now>\nline2\nline3\nline4"}]'
expect '{}' "$turn" "summary='Antigravity · r' body='Done &lt;now&gt;
line2
line3'"
expect '{}' '[{"type":"PLANNER_RESPONSE","content":"old"},{"type":"USER_INPUT","content":"b"}]' "summary='Antigravity · r' body='Turn complete'"
expect '{terminationReason: "ERROR"}' '[]' "summary='Antigravity · r' body='Stopped: ERROR'"
expect '{terminationReason: "ERROR"}' "$turn" "summary='Antigravity · r' body='Stopped: ERROR
Done &lt;now&gt;
line2'"
# The newest response counts, even when only an earlier one has text.
calling='[{"type":"USER_INPUT","content":"b"},{"type":"PLANNER_RESPONSE","content":"Editing a.txt now.","tool_calls":[{"name":"write_file"}]},{"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command"}]}]'
expect '{}' "$calling" "summary='Antigravity · r' body='Turn complete'"
expect '{terminationReason: "ERROR"}' "$calling" "summary='Antigravity · r' body='Stopped: ERROR'"
expect '{terminationReason: "USER_CANCELED"}' "$turn" ""
expect '{conversationId: "sub"}' "$turn" ""

# The hook itself, with the toast printed instead of sent.
sed 's/^exec notify-send .*/printf "%s|%s\\n" "$summary" "$body"/' "$package"/bin/antigravity-notify >notify
grep -q '^printf' notify
run() { jq -nc --arg t "$1" '{conversationId: "c", rootConversationId: "c", cwd: "/w/r", terminationReason: "NO_TOOL_CALL", transcriptPath: $t}' | bash notify 2>err; }
big() { jq -nc --arg c "$1" '{type: "GENERIC", content: ($c * 5000000)}'; }
# A record cut by the 4 MiB window is dropped; the reply after it stays.
{
	jq -nc '{type: "PLANNER_RESPONSE", content: "old"}'
	big y
	jq -nc '{type: "USER_INPUT", content: "b"}, {type: "PLANNER_RESPONSE", content: "fresh"}'
} >cut.jsonl
[ "$(run cut.jsonl)" = "Antigravity · r|fresh" ]
ln -s cut.jsonl link.jsonl
[ "$(run link.jsonl)" = "Antigravity · r|fresh" ]
# A window with no whole step toasts generically and says why.
{
	jq -nc '{type: "USER_INPUT", content: "b"}'
	jq -nc --arg c z '{type: "PLANNER_RESPONSE", content: ($c * 5000000)}'
} >huge.jsonl
[ "$(run huge.jsonl)" = "Antigravity · r|Turn complete" ]
grep -q 'no complete turn step' err
[ "$(run missing.jsonl)" = "Antigravity · r|Turn complete" ]
grep -q 'unreadable transcript' err
touch "$out"
