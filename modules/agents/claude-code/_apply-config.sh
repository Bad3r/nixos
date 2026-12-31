# shellcheck shell=bash
# The single-quoted $names in the jq filters are jq variables.
# shellcheck disable=SC2016
settings_template=$1
claude_json_template=$2
state_template=$3

settings="$HOME/.claude/settings.json"
claude_json="$HOME/.claude.json"
state="$HOME/.claude/.nix-managed.json"

tmp_files=()
cleanup() {
	if [ "${#tmp_files[@]}" -gt 0 ]; then
		rm -f -- "${tmp_files[@]}"
	fi
}
trap cleanup EXIT

mkdir -p "$HOME/.claude"

# The keys the previous switch wrote. Without a record nothing is deleted, so
# the first run only adds and overwrites.
if [ -e "$state" ]; then
	if ! jq -e --slurp '
      length == 1
      and (.[0] | type == "object" and .version == 1
        and ([.settings, .claudeJson, .mcpServers]
          | all(type == "array" and all(.[]; type == "string"))))
    ' "$state" >/dev/null 2>&1; then
		echo "claude-code-apply-config: $state is not a version 1 record; fix it, or delete it to reseed" >&2
		exit 1
	fi
	previous=$state
else
	previous=$(mktemp)
	tmp_files+=("$previous")
	printf '%s\n' '{"version":1,"settings":[],"claudeJson":[],"mcpServers":[]}' >"$previous"
fi

# stage_merge TARGET TEMPLATE FILTER: a missing or empty TARGET reads as {};
# anything but one JSON object aborts before any live file is replaced.
# Leaves the staged file path in staged_tmp.
stage_merge() {
	local target=$1 template=$2 filter=$3
	staged_tmp=$(mktemp "$target.nix-XXXXXX")
	tmp_files+=("$staged_tmp")
	if ! {
		if [ -s "$target" ]; then cat -- "$target"; else printf '{}\n'; fi
	} | jq --slurp --arg target "$target" \
		--slurpfile nix "$template" --slurpfile state "$previous" '
      if length == 1 and (.[0] | type) == "object" then .[0]
      else error("\($target) is not a single JSON object") end
      | '"$filter" >"$staged_tmp"; then
		echo "claude-code-apply-config: $target left unchanged" >&2
		exit 1
	fi
}

stage_merge "$settings" "$settings_template" '
  $nix[0] as $declared
  | reduce (($state[0].settings) - ($declared | keys))[] as $key (.; del(.[$key]))
  | . + $declared
'
settings_tmp=$staged_tmp

stage_merge "$claude_json" "$claude_json_template" '
  ($nix[0] | del(.mcpServers)) as $declared
  | ($nix[0].mcpServers // {}) as $servers
  | reduce (($state[0].claudeJson) - ($declared | keys))[] as $key (.; del(.[$key]))
  | . + $declared
  | .mcpServers |= (
      (. // {})
      | if type == "object" then . else error("mcpServers is not an object") end
      | reduce (($state[0].mcpServers) - ($servers | keys))[] as $name (.; del(.[$name]))
      | . + $servers
    )
'
claude_json_tmp=$staged_tmp

state_tmp=$(mktemp "$state.nix-XXXXXX")
tmp_files+=("$state_tmp")
cat -- "$state_template" >"$state_tmp"

mv -f -- "$settings_tmp" "$settings"
mv -f -- "$claude_json_tmp" "$claude_json"
mv -f -- "$state_tmp" "$state"

echo "Claude Code: settings.json and .claude.json updated"
