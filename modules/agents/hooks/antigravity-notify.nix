# Antigravity turn completions as desktop toasts with the reply's first
# lines. agy has no notification hook event; its built-in notifications
# (notifications in antigravity-cli/_settings.nix) still cover approvals.
# A Stop hook cannot see another hook's decision, so a turn that round-report
# sends back toasts at both of its stops.
{ config, ... }:
{
  flake.lib.agents._internal.hooks.raw.antigravity-notify = {
    name = "antigravity-notify";
    event = "Stop";
    timeout = 10;
    package =
      pkgs:
      let
        # Prints shell assignments for summary and body, or nothing for a
        # subagent or a canceled turn. Reads the payload and the transcript's
        # turn steps as two inputs.
        filter = pkgs.writeText "antigravity-notify.jq" (
          builtins.readFile ../_notify.jq
          + ''
            def reply: [.[]? | objects | select(.type == "USER_INPUT" or .type == "PLANNER_RESPONSE")]
              | (map(.type) | rindex("USER_INPUT")) as $turn
              | .[(($turn // -1) + 1):]
              | map(select(.type == "PLANNER_RESPONSE")) | last // {}
              | .content | text | if test("\\S") then . else "" end;
            (input | if type == "array" then . else [] end) as $steps
            | if type != "object" then error("payload is not an object") else . end
            | select((.conversationId // "") == (.rootConversationId // .conversationId // ""))
            | select(.terminationReason != "USER_CANCELED")
            | ($steps | reply) as $reply
            | (if (.terminationReason // "") != "NO_TOOL_CALL" then "Stopped: \(.terminationReason // "unknown")\n\($reply)"
               elif $reply != "" then $reply
               else "Turn complete" end) as $msg
            | {summary: title("Antigravity"), body: ($msg | excerpt)}
            | fields
          ''
        );
      in
      pkgs.writeShellApplication {
        name = "antigravity-notify";
        passthru = { inherit filter; };
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
          pkgs.libnotify
        ];
        text = ''
          filter=${filter}

        ''
        + builtins.readFile ./_antigravity-notify.sh;
      };

    antigravity = { };
  };

  perSystem =
    { pkgs, ... }:
    {
      checks."agents/hooks/antigravity-notify" =
        let
          package = config.flake.lib.agents._internal.hooks.raw.antigravity-notify.package pkgs;
          inherit (package) filter;
        in
        pkgs.runCommandLocal "agent-hook-antigravity-notify-check"
          {
            passthru.runtimeCheck = true;
            nativeBuildInputs = [ pkgs.jq ];
          }
          (
            ''
              package=${package}
              filter=${filter}

            ''
            + builtins.readFile ../../../tests/antigravity-notify/run.sh
          );
    };
}
