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
          ''
            package=${package}
            filter=${filter}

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
            sed 's/^exec notify-send .*/printf "%s|%s\\n" "$summary" "$body"/' "$package"/bin/antigravity-notify > notify
            grep -q '^printf' notify
            run() { jq -nc --arg t "$1" '{conversationId: "c", rootConversationId: "c", cwd: "/w/r", terminationReason: "NO_TOOL_CALL", transcriptPath: $t}' | bash notify 2> err; }
            big() { jq -nc --arg c "$1" '{type: "GENERIC", content: ($c * 5000000)}'; }
            # A record cut by the 4 MiB window is dropped; the reply after it stays.
            { jq -nc '{type: "PLANNER_RESPONSE", content: "old"}'; big y; jq -nc '{type: "USER_INPUT", content: "b"}, {type: "PLANNER_RESPONSE", content: "fresh"}'; } > cut.jsonl
            [ "$(run cut.jsonl)" = "Antigravity · r|fresh" ]
            ln -s cut.jsonl link.jsonl
            [ "$(run link.jsonl)" = "Antigravity · r|fresh" ]
            # A window with no whole step toasts generically and says why.
            { jq -nc '{type: "USER_INPUT", content: "b"}'; jq -nc --arg c z '{type: "PLANNER_RESPONSE", content: ($c * 5000000)}'; } > huge.jsonl
            [ "$(run huge.jsonl)" = "Antigravity · r|Turn complete" ]
            grep -q 'no complete turn step' err
            [ "$(run missing.jsonl)" = "Antigravity · r|Turn complete" ]
            grep -q 'unreadable transcript' err
            touch "$out"
          '';
    };
}
