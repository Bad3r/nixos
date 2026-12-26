# Refreshes the feature flags Claude Code reads from ~/.claude.json while
# telemetry is off (CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF in _env.nix).
# Claude Code only fetches flags with telemetry on, so this asks the same
# endpoint with no account, organization, email, device id or credential.
#
# That answer lacks the rollouts evaluated per account. The merge therefore
# changes a cached flag only when its anonymous value differs from the one last
# recorded in ~/.claude/.nix-flag-base.json. Flags missing from an answer stay
# as they are, because the endpoint intermittently omits some.
{ lib, pkgs }:
let
  # The client key every Claude Code release ships.
  endpoint = "https://api.anthropic.com/api/eval/sdk-zAZezfDKGoZuXXKe";

  mergeFlags = pkgs.writeShellApplication {
    name = "claude-code-merge-flags";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    # The single-quoted $names in the jq filters are jq variables.
    excludeShellChecks = [ "SC2016" ];
    text = ''
      response=$1
      claude_json="$HOME/.claude.json"
      base="$HOME/.claude/.nix-flag-base.json"

      work=$(mktemp -d)
      new_json=
      new_base=
      cleanup() {
        rm -rf -- "$work"
        if [ -n "$new_json" ]; then rm -f -- "$new_json"; fi
        if [ -n "$new_base" ]; then rm -f -- "$new_base"; fi
      }
      trap cleanup EXIT

      mkdir -p "$HOME/.claude"
      if [ -s "$base" ]; then cat -- "$base"; else printf '{}\n'; fi >"$work/base.json"
      if ! jq -e --slurp 'length == 1 and (.[0] | type) == "object"' "$work/base.json" >/dev/null 2>&1; then
        echo "claude-code-merge-flags: $base is not a single JSON object; fix it, or delete it to reseed" >&2
        exit 1
      fi

      jq -e '
        .features
        | with_entries(
            select(.value | type == "object" and (has("value") or has("defaultValue")))
            | .value |= (if has("value") then .value else .defaultValue end)
          )
        | if length == 0 then error("no flags served") else . end
      ' "$response" >"$work/served.json"

      new_json=$(mktemp "$claude_json.nix-XXXXXX")
      if [ -s "$claude_json" ]; then cat -- "$claude_json"; else printf '{}\n'; fi |
        jq --slurp --slurpfile base "$work/base.json" --slurpfile served "$work/served.json" '
          if length == 1 and (.[0] | type) == "object" then .[0]
          else error("~/.claude.json is not a single JSON object") end
          | $base[0] as $base | $served[0] as $served
          | (.cachedGrowthBookFeatures // .cachedFeatureFlags // {}) as $cached
          | (
              $cached
              + ($served | with_entries(select(
                  .key as $k
                  | ($cached | has($k) | not) or (($base | has($k)) and $base[$k] != .value)
                )))
            ) as $merged
          | (now * 1000 | floor) as $at
          | . + {
              cachedFeatureFlags: $merged,
              cachedFeatureFlagsAt: $at,
              cachedGrowthBookFeatures: $merged,
              cachedGrowthBookFeaturesAt: $at
            }
        ' >"$new_json"

      new_base=$(mktemp "$base.nix-XXXXXX")
      jq -n --slurpfile base "$work/base.json" --slurpfile served "$work/served.json" \
        '$base[0] + $served[0]' >"$new_base"

      mv -f -- "$new_json" "$claude_json"
      new_json=
      mv -f -- "$new_base" "$base"
      new_base=

      echo "Claude Code: $(jq length "$work/served.json") feature flags refreshed"
    '';
  };

  refreshFlags = pkgs.writeShellApplication {
    name = "claude-code-refresh-flags";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gnugrep
      pkgs.jq
      mergeFlags
    ];
    text = ''
      binary=$(readlink -ev -- "$1")
      switch=CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF
      if [[ $(head -c 2 -- "$binary") != '#!' ]] && ! LC_ALL=C grep -qaF -- "$switch" "$binary"; then
        echo "claude-code-refresh-flags: this Claude Code no longer reads $switch, so cached flags are ignored" >&2
        exit 1
      fi
      version=$("$binary" --version)
      version=''${version%% *}

      response=$(mktemp)
      trap 'rm -f -- "$response"' EXIT
      # A constant id keeps percentage rollouts from moving between refreshes.
      jq -n --arg version "$version" '{
        attributes: {
          id: "anonymous",
          platform: "linux",
          userType: "external",
          appVersion: $version,
          entrypoint: "cli"
        },
        forcedVariations: {},
        forcedFeatures: [],
        url: ""
      }' | curl --silent --show-error --fail --max-time 20 \
        --user-agent curl --header 'Content-Type: application/json' \
        --data-binary @- --output "$response" ${lib.escapeShellArg endpoint}
      claude-code-merge-flags "$response"
    '';
  };
in
{
  inherit mergeFlags refreshFlags;
}
