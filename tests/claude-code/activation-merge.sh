# shellcheck shell=bash
# modules/agents/claude-code/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2154
apply() {
	"$apply_config" "$settings_template" "$claude_json_template" "$state_template"
}
check() {
	local file=$1 query=$2 expected=$3 actual
	actual=$(jq -cS "$query" "$file")
	if [ "$actual" != "$expected" ]; then
		echo "FAIL: $file: $query: expected $expected, got $actual" >&2
		exit 1
	fi
}
seed() {
	export HOME=$PWD/$1
	mkdir -p "$HOME/.claude"
}
put() {
	install -m 600 "$1" "$2"
}

# A record from the previous switch.
seed recorded
put "$live_settings" "$HOME/.claude/settings.json"
put "$live_claude_json" "$HOME/.claude.json"
put "$previous_state" "$HOME/.claude/.nix-managed.json"
apply
s=$HOME/.claude/settings.json
c=$HOME/.claude.json
check "$s" 'has("staleKey")' false
check "$s" '.tui' '"fullscreen"'
check "$s" '.model' '"nix-model"'
check "$s" '.enabledPlugins' '{"kept@mkt":true}'
check "$s" '.permissions' '{"allow":["Read(**)"]}'
check "$c" 'has("staleUi")' false
check "$c" '.numStartups' 7
check "$c" '.theme' '"dark"'
check "$c" '.mcpServers.ctx7' '{"type":"http","url":"https://example.invalid/mcp"}'
check "$c" '.mcpServers | has("oldNix")' false
check "$c" '.mcpServers.mine' '{"command":"keep-me"}'
cmp "$state_template" "$HOME/.claude/.nix-managed.json"

# A second run changes nothing.
cp "$s" settings.first
cp "$c" claude-json.first
apply
cmp settings.first "$s"
cmp claude-json.first "$c"

# Without a record nothing is deleted, and the record is seeded.
seed first-run
put "$live_settings" "$HOME/.claude/settings.json"
put "$live_claude_json" "$HOME/.claude.json"
apply
check "$HOME/.claude/settings.json" 'has("staleKey")' true
check "$HOME/.claude/settings.json" '.model' '"nix-model"'
check "$HOME/.claude.json" '.mcpServers | has("oldNix")' true
cmp "$state_template" "$HOME/.claude/.nix-managed.json"

# An empty settings.json and a missing ~/.claude.json read as {}.
seed empty
: >"$HOME/.claude/settings.json"
apply
check "$HOME/.claude/settings.json" '.model' '"nix-model"'
check "$HOME/.claude.json" '.mcpServers.ctx7.type' '"http"'

# A record that is not version 1 aborts before any file changes.
n=0
for record in 'not json' "" '{"version":2,"settings":[],"claudeJson":[],"mcpServers":[]}'; do
	n=$((n + 1))
	seed "corrupt-$n"
	put "$live_settings" "$HOME/.claude/settings.json"
	printf '%s' "$record" >"$HOME/.claude/.nix-managed.json"
	if apply; then
		echo "FAIL: record accepted: $record" >&2
		exit 1
	fi
	cmp "$live_settings" "$HOME/.claude/settings.json"
	[ ! -e "$HOME/.claude.json" ]
done

# A live file that is not one JSON object aborts and stays as is.
seed not-object
printf '[]' >"$HOME/.claude/settings.json"
if apply; then
	echo "FAIL: array settings.json accepted" >&2
	exit 1
fi
[ "$(cat "$HOME/.claude/settings.json")" = "[]" ]

# A bad ~/.claude.json aborts before settings.json or the state record changes.
n=0
for bad in '[]' '{"mcpServers":[]}'; do
	n=$((n + 1))
	seed "bad-claude-json-$n"
	put "$live_settings" "$HOME/.claude/settings.json"
	put "$previous_state" "$HOME/.claude/.nix-managed.json"
	printf '%s' "$bad" >"$HOME/.claude.json"
	if apply; then
		echo "FAIL: bad ~/.claude.json accepted: $bad" >&2
		exit 1
	fi
	cmp "$live_settings" "$HOME/.claude/settings.json"
	cmp "$previous_state" "$HOME/.claude/.nix-managed.json"
	[ "$(cat "$HOME/.claude.json")" = "$bad" ]
	[ -z "$(find "$HOME" -name '*.nix-??????')" ]
done

echo "ok: claude-code-apply-config contract" >"$out"
