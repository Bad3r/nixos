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
    text = builtins.readFile ./_merge-flags.sh;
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
      endpoint=${lib.escapeShellArg endpoint}

    ''
    + builtins.readFile ./_refresh-flags.sh;
  };
in
{
  inherit mergeFlags refreshFlags;
}
