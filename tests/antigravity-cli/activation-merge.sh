# shellcheck shell=bash
# modules/agents/antigravity-cli/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2016,SC2154
set -euo pipefail
apply() {
	PATH="/nonexistent" "$apply_config" \
		"$mcp_template" \
		"$hooks_template" \
		"$plugins_template" \
		"$user_settings_template" \
		"$state_template" \
		"$cli_settings_template" \
		"$hub_storage_template"
}
check_state() {
	local actual_file=$1 template_file=$2 hub_target=$3 hub_tpl=${4:-$hub_storage_template} expected_file
	expected_file=$(mktemp)
	jq -cS --arg target "$hub_target" --slurpfile hub "$hub_tpl" '
    ($hub[0] | keys) as $keys
    | . + {
        hubStorageByTarget: (
          if ($keys | length) > 0 and $target != "" then
            { ($target): $keys }
          else
            {}
          end
        )
      }
  ' "$template_file" >"$expected_file"
	cmp "$expected_file" "$actual_file"
	rm -f -- "$expected_file"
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
	unset XDG_CONFIG_HOME
	export HOME=$PWD/$1
	mkdir -p "$HOME"
}
put() {
	mkdir -p "$(dirname "$2")"
	install -m 600 "$1" "$2"
}

# 1. First run replaces stale rules, preserves provenance and runtime prefs.
seed initial
put "$live_mcp" "$HOME/.gemini/config/mcp_config.json"
put "$live_hooks" "$HOME/.gemini/config/hooks.json"
put "$live_config" "$HOME/.gemini/config/config.json"
put "$live_cli_settings" "$HOME/.gemini/antigravity-cli/settings.json"
put "$live_hub_storage" "$HOME/.config/Antigravity/app_storage.json"
apply

mcp="$HOME/.gemini/config/mcp_config.json"
hooks="$HOME/.gemini/config/hooks.json"
cfg="$HOME/.gemini/config/config.json"
cli="$HOME/.gemini/antigravity-cli/settings.json"
hub="$HOME/.config/Antigravity/app_storage.json"
state="$HOME/.gemini/config/.nix-managed.json"

check "$mcp" '.mcpServers["google-developer-knowledge_google-developer-knowledge"].disabled' true
check "$mcp" '.mcpServers["custom-local"].command' '"keep-me"'
check "$mcp" '.mcpServers.deepwiki.serverUrl' '"https://mcp.deepwiki.com/mcp"'

check "$hooks" 'has("herdr")' false
check "$hooks" 'has("herdr-antigravity-session")' true
check "$hooks" 'has("scratch-guard")' true
check "$hooks" '.["user-custom"].PreInvocation[0].command' '"echo custom"'

check "$cfg" '.plugins.cloudflare.installedFrom.marketplace' '"antigravity-plugins-partners"'
check "$cfg" '.plugins.cloudflare.enabled' true
check "$cfg" '.plugins.egm.enabled' false
check "$cfg" '.plugins.swarm.enabled' true
check "$cfg" '.sidecars["swarm/swarm_board"].projectId' '"6d5a6539-3b2c-4eee-8a29-dfbef460159a"'
check "$cfg" '.userSettings.customThemeSeedsDark' '{"background":"#121314","foregroundOverride":"#bbbebf","primary":"#3994bc"}'
check "$cfg" '.userSettings.customThemeSeedsLight.primary' '"#007acc"'
check "$cfg" '.userSettings.themeMode' '"THEME_MODE_DARK"'
check "$cfg" '.userSettings.globalPermissionGrants.allow' '["command(git)"]'

check "$cli" '.agentMode' '"auto"'
check "$cli" '.toolPermission' '"proceed-in-sandbox"'
check "$cli" '.model' '"Orchestrator (Neon)"'
check "$cli" '.orchestrator.planner' '"Gemini 4 Carbon (High)"'
check "$cli" '.trustedWorkspaces' '["/home/vx/nixos"]'
check "$hub" '.autoCheckForUpdates' '"false"'
check "$hub" '.["enable-wcv-three-layer-stack"]' '"true"'
check "$hub" '.runInBackground' '"false"'
check_state "$state" "$state_template" "$hub"

for f in "$mcp" "$hooks" "$cfg" "$cli" "$hub" "$state"; do
	[ "$(stat -c %a "$f")" = "600" ]
done

# 2. Second run is byte-for-byte idempotent and preserves inodes when nothing changed.
cp "$mcp" mcp.first
cp "$hooks" hooks.first
cp "$cfg" cfg.first
cp "$cli" cli.first
cp "$hub" hub.first
hub_inode="$(stat -c %i "$hub")"
cfg_inode="$(stat -c %i "$cfg")"
state_inode="$(stat -c %i "$state")"
apply
cmp mcp.first "$mcp"
cmp hooks.first "$hooks"
cmp cfg.first "$cfg"
cmp cli.first "$cli"
cmp hub.first "$hub"
[ "$(stat -c %i "$hub")" = "$hub_inode" ]
[ "$(stat -c %i "$cfg")" = "$cfg_inode" ]
[ "$(stat -c %i "$state")" = "$state_inode" ]

# 2b. Mixed .herdr preserves custom entries while stripping the legacy herdr-agent-state.sh hook.
jq --arg legacyCmd "bash '/home/vx/.gemini/config/hooks/herdr-agent-state.sh' session" '.herdr = {
  PreInvocation: [
    { type: "command", command: $legacyCmd, timeout: 10 },
    { type: "command", command: "echo keep-herdr-custom" }
  ],
  PostToolUse: [
    { matcher: "run_command", hooks: [ { type: "command", command: "echo keep-post" } ] }
  ]
}' "$hooks" >"$hooks.mixed"
mv "$hooks.mixed" "$hooks"
chmod 0600 "$hooks"
apply
check "$hooks" '.herdr.PreInvocation | length' 1
check "$hooks" '.herdr.PreInvocation[0].command' '"echo keep-herdr-custom"'
check "$hooks" '.herdr.PostToolUse[0].matcher' '"run_command"'

# 3. Dropping entries removes only Nix-managed keys and keeps installedFrom on plugins.
"$apply_config" \
	"$reduced_mcp_template" \
	"$reduced_hooks_template" \
	"$reduced_plugins_template" \
	"$reduced_user_settings_template" \
	"$reduced_state_template" \
	"$reduced_cli_template" \
	"$reduced_hub_template"
check "$mcp" '.mcpServers | has("deepwiki")' false
check "$mcp" '.mcpServers | has("custom-local")' true
check "$hooks" 'has("herdr-antigravity-session")' false
check "$hooks" 'has("user-custom")' true
check "$cfg" '.plugins | has("swarm")' false
check "$cfg" '.plugins | has("egm")' false
check "$cfg" '.plugins.cloudflare.enabled' true
check "$cfg" '.userSettings | has("customThemeSeedsDark")' false
check "$cfg" '.userSettings | has("themeMode")' false
check "$cfg" '.userSettings.customThemeSeedsLight.primary' '"#007acc"'
check "$cfg" '.userSettings.globalPermissionGrants.allow' '["command(git)"]'
check "$cli" 'has("toolPermission")' false
check "$cli" '.model' '"Orchestrator (Neon)"'
check "$hub" 'has("autoCheckForUpdates")' false
check "$hub" '.["enable-wcv-three-layer-stack"]' '"true"'
check "$hub" '.runInBackground' '"false"'

# 4. Hub-only/CLI-only mode omits disabled app files while retaining ownership across transitions.
seed hub-only
export XDG_CONFIG_HOME="$HOME/xdg-custom"
"$apply_config" \
	"$mcp_template" \
	"$hooks_template" \
	"$plugins_template" \
	"$user_settings_template" \
	"$state_template" \
	"" \
	"$hub_storage_template"
[ ! -e "$HOME/.gemini/antigravity-cli/settings.json" ]
check "$HOME/.gemini/config/config.json" '.plugins.cloudflare.enabled' true
check "$XDG_CONFIG_HOME/Antigravity/app_storage.json" '.autoCheckForUpdates' '"false"'
[ "$(stat -c %a "$XDG_CONFIG_HOME/Antigravity")" = "700" ]
[ "$(stat -c %a "$XDG_CONFIG_HOME/Antigravity/app_storage.json")" = "600" ]

# Explicit xdgConfigHome argument overrides XDG_CONFIG_HOME (matching HM service behavior).
explicit_xdg="$HOME/xdg-explicit"
"$apply_config" \
	"$mcp_template" \
	"$hooks_template" \
	"$plugins_template" \
	"$user_settings_template" \
	"$state_template" \
	"" \
	"$hub_storage_template" \
	"$explicit_xdg"
check "$explicit_xdg/Antigravity/app_storage.json" '.autoCheckForUpdates' '"false"'
[ "$(stat -c %a "$explicit_xdg/Antigravity")" = "700" ]

seed cli-hub-cli
"$apply_config" \
	"$mcp_template" \
	"$hooks_template" \
	"$plugins_template" \
	"$user_settings_template" \
	"$state_template" \
	"$cli_settings_template" \
	"$hub_storage_template"
"$apply_config" \
	"$mcp_template" \
	"$hooks_template" \
	"$plugins_template" \
	"$user_settings_template" \
	"$reduced_state_template" \
	"" \
	""
check "$HOME/.gemini/config/.nix-managed.json" '.cliSettings' '["agentMode","permissions","toolPermission"]'
check "$HOME/.gemini/config/.nix-managed.json" '.hubStorageByTarget[$ENV.HOME + "/.config/Antigravity/app_storage.json"]' '["autoCheckForUpdates"]'
"$apply_config" \
	"$reduced_mcp_template" \
	"$reduced_hooks_template" \
	"$reduced_plugins_template" \
	"$user_settings_template" \
	"$reduced_state_template" \
	"$reduced_cli_template" \
	"$reduced_hub_template"
check "$HOME/.gemini/antigravity-cli/settings.json" 'has("toolPermission")' false
check "$HOME/.gemini/antigravity-cli/settings.json" '.agentMode' '"auto"'
check "$HOME/.config/Antigravity/app_storage.json" 'has("autoCheckForUpdates")' false

# 4c. Switching xdgConfigHome preserves unrelated roots and still prunes keys when returning.
seed xdg-switch
xdg1="$HOME/xdg1"
xdg2="$HOME/xdg2"
"$apply_config" \
	"$mcp_template" \
	"$hooks_template" \
	"$plugins_template" \
	"$user_settings_template" \
	"$state_template" \
	"$cli_settings_template" \
	"$hub_storage_template" \
	"$xdg1"
put "$live_hub_storage" "$xdg2/Antigravity/app_storage.json"
"$apply_config" \
	"$reduced_mcp_template" \
	"$reduced_hooks_template" \
	"$reduced_plugins_template" \
	"$user_settings_template" \
	"$reduced_state_template" \
	"$reduced_cli_template" \
	"$reduced_hub_template" \
	"$xdg2"
check "$xdg2/Antigravity/app_storage.json" '.autoCheckForUpdates' '"true"'
check "$xdg2/Antigravity/app_storage.json" '.runInBackground' '"false"'
"$apply_config" \
	"$reduced_mcp_template" \
	"$reduced_hooks_template" \
	"$reduced_plugins_template" \
	"$user_settings_template" \
	"$reduced_state_template" \
	"$reduced_cli_template" \
	"$reduced_hub_template" \
	"$xdg1"
check "$xdg1/Antigravity/app_storage.json" 'has("autoCheckForUpdates")' false
check "$xdg2/Antigravity/app_storage.json" '.autoCheckForUpdates' '"true"'
check "$HOME/.gemini/config/.nix-managed.json" '.hubStorageByTarget' '{}'

# 5. Corrupt .nix-managed.json fails --check and apply before touching live files.
seed corrupt-state
put "$live_config" "$HOME/.gemini/config/config.json"
printf 'not json' >"$HOME/.gemini/config/.nix-managed.json"
if "$apply_config" --check "" "" "" "" "" "$cli_settings_template" "$hub_storage_template"; then
	echo "FAIL: --check accepted corrupt .nix-managed.json" >&2
	exit 1
fi
if apply; then
	echo "FAIL: corrupt .nix-managed.json accepted" >&2
	exit 1
fi
jq '. + { hubStorageByTarget: 123 }' "$state_template" >"$HOME/.gemini/config/.nix-managed.json"
if "$apply_config" --check "" "" "" "" "" "$cli_settings_template" "$hub_storage_template"; then
	echo "FAIL: --check accepted non-object hubStorageByTarget" >&2
	exit 1
fi
jq '. + { hubStorageByTarget: { "/tmp/a": [123] } }' "$state_template" >"$HOME/.gemini/config/.nix-managed.json"
if "$apply_config" --check "" "" "" "" "" "$cli_settings_template" "$hub_storage_template"; then
	echo "FAIL: --check accepted non-string element in hubStorageByTarget" >&2
	exit 1
fi
cmp "$live_config" "$HOME/.gemini/config/config.json"

# 6. Non-object live files fail --check and apply before replacing earlier staged files.
seed non-object-live
put "$live_mcp" "$HOME/.gemini/config/mcp_config.json"
printf '[]' >"$HOME/.gemini/config/config.json"
if "$apply_config" --check "" "" "" "" "" "$cli_settings_template" "$hub_storage_template"; then
	echo "FAIL: --check accepted array config.json" >&2
	exit 1
fi
if apply; then
	echo "FAIL: array config.json accepted" >&2
	exit 1
fi
cmp "$live_mcp" "$HOME/.gemini/config/mcp_config.json"
[ "$(cat "$HOME/.gemini/config/config.json")" = "[]" ]

seed non-object-hub
put "$live_config" "$HOME/.gemini/config/config.json"
mkdir -p "$HOME/.config/Antigravity"
printf '[]' >"$HOME/.config/Antigravity/app_storage.json"
if "$apply_config" --check "" "" "" "" "" "" "$hub_storage_template"; then
	echo "FAIL: --check accepted array app_storage.json" >&2
	exit 1
fi
if apply; then
	echo "FAIL: array app_storage.json accepted" >&2
	exit 1
fi
cmp "$live_config" "$HOME/.gemini/config/config.json"
[ "$(cat "$HOME/.config/Antigravity/app_storage.json")" = "[]" ]

echo "ok: antigravity-apply-config contract" >"$out"
