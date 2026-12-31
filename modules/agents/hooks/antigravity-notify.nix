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
          tailBytes=$((4 << 20))
          payload=$(cat)
          transcript=$(jq -er 'objects | .transcriptPath // ""' <<<"$payload")
          steps='[]'
          # Without its transcript the toast still shows, with a generic body.
          # The read is bounded by bytes, since one tool result can be huge; a
          # cut first record is dropped.
          if [ -n "$transcript" ]; then
            if ! size=$(stat -L -c %s -- "$transcript") || ! steps=$(
              tail -c "$tailBytes" -- "$transcript" |
                if [ "$size" -gt "$tailBytes" ]; then tail -n +2; else cat; fi |
                jq -cs '[.[] | objects | select(.type == "USER_INPUT" or .type == "PLANNER_RESPONSE") | {type, content}]'
            ); then
              echo "antigravity-notify: unreadable transcript $transcript" >&2
              steps='[]'
            elif [ "$steps" = '[]' ] && [ "$size" -gt "$tailBytes" ]; then
              echo "antigravity-notify: no complete turn step in the last $tailBytes bytes of $transcript" >&2
            fi
          fi
          fields=$(jq -r -f ${filter} <(printf '%s\n' "$payload") <(printf '%s\n' "$steps"))
          if [ -z "$fields" ]; then
            exit 0
          fi
          summary=Antigravity
          body=
          eval "$fields"
          exec notify-send --app-name=Antigravity --icon=antigravity -- "$summary" "$body"
        '';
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
