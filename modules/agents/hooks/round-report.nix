# Round report: Claude and Antigravity log failed tool calls; each harness
# snapshots the git tree when a user turn starts and, when the agent stops,
# shows the files changed and calls failed that round and sends the agent
# back once to lead with its change summary and append unmentioned files,
# failure accounting, and test or check outcomes. Git cannot tell which session
# changed a file in a shared checkout, so edit tools log the state they leave
# each file in: a file still as another session's edit left it is listed apart
# and needs no account. Changes made by commands are not logged and still count
# for every session whose round they fall in, unless another session's edit tool
# writes the same file afterwards, which credits the file to that session. An
# untracked directory with too many files to list is one entry, which always
# counts for this session. Codex's PostToolUse carries no exit code, so its
# rounds report files only. Antigravity's Stop reply has no display-only field,
# so its report appears only when it sends the agent back, and a command still
# running when run_command returns (past WaitMsBeforeAsync) reports no exit code,
# so its failure goes unlogged. State lives under the session's scratch directory.
{ config, lib, ... }:
let
  inherit (config.flake.lib.agents) scratchDir;

  script =
    pkgs: command:
    pkgs.writeShellApplication {
      name = "agent-round-report-${command}";
      runtimeInputs = [
        pkgs.git
        pkgs.python3
      ];
      text = ''
        export ROUND_REPORT_SCRATCH=${lib.escapeShellArg scratchDir}
        exec python3 -I ${./round-report.py} ${command}
      '';
    };
in
{
  flake.lib.agents._internal.hooks.raw = {
    round-report-failures = {
      name = "round-report-failures";
      event = "PostToolUseFailure";
      timeout = 10;
      package = pkgs: script pkgs "log-failure";
      claude = { };
    };

    # Antigravity reports a failed command's exit code only in a PostToolUse result.
    round-report-failures-antigravity = {
      name = "round-report-failures-antigravity";
      event = "PostToolUse";
      timeout = 10;
      package = pkgs: script pkgs "log-failure";
      antigravity.matcher = "*";
    };

    round-report-edits = {
      name = "round-report-edits";
      event = "PostToolUse";
      timeout = 10;
      package = pkgs: script pkgs "log-edit";
      antigravity.matcher = "write_file|edit_file";
      claude.matcher = "Write|Edit|MultiEdit|NotebookEdit";
      codex.matcher = "apply_patch";
    };

    # Antigravity has no prompt event; a user turn starts at its first PreInvocation.
    round-report-start-antigravity = {
      name = "round-report-start-antigravity";
      event = "PreInvocation";
      timeout = 30;
      package = pkgs: script pkgs "round-start";
      antigravity = { };
    };

    round-report-start = {
      name = "round-report-start";
      event = "UserPromptSubmit";
      timeout = 30;
      package = pkgs: script pkgs "round-start";
      claude = { };
      codex = { };
    };

    round-report = {
      name = "round-report";
      event = "Stop";
      timeout = 30;
      package = pkgs: script pkgs "round-end";
      antigravity = { };
      claude = { };
      codex = { };
    };
  };

  perSystem =
    { pkgs, ... }:
    {
      checks."agents/hooks/round-report" =
        pkgs.runCommandLocal "agent-hook-round-report-check"
          {
            passthru.runtimeCheck = true;
            roundReport = ./round-report.py;
            nativeBuildInputs = [
              pkgs.git
              pkgs.jq
              pkgs.python3
            ];
          }
          ''
            set -euo pipefail
            export ROUND_REPORT_SCRATCH=$PWD/scratch HOME=$PWD/home
            unset CODEX_HOME
            hook() { python3 -I "$roundReport" "$@"; }
            repo=$PWD/repo
            commit() { git -C "$repo" -c user.name=t -c user.email=t@t commit -q "$@"; }
            git init -q "$repo"
            echo tracked > "$repo/old.txt"
            git -C "$repo" add old.txt
            commit -m init
            echo keep > "$repo/dirty-before.txt"
            payload() { jq -nc --arg cwd "$repo" "{session_id: \"s\", cwd: \$cwd} + $1"; }
            stop() { local extra="''${3:-}"; payload "{last_assistant_message: \"$1\", stop_hook_active: ''${2:-false}} + ''${extra:-{\}}" | hook round-end; }
            fail() { payload "{tool_name: \"Bash\", tool_input: {command: \"$1\"}, error: \"Exit code $2\\nerr\"}" | hook log-failure; }

            # Changed files and real failures block; benign exits, interrupts and
            # files dirty before the round do not count.
            payload '{}' | hook round-start
            echo new > "$repo/changed.txt"
            fail 'ls /nope' 2
            fail 'find /nope -name x' 1
            fail 'rg foo src' 1
            fail 'grep foo x 2>&1' 1
            fail 'grep -n foo x\npytest tests' 1
            payload '{tool_name: "Bash", tool_input: {command: "sleep 9"}, error: "Interrupted", is_interrupt: true}' | hook log-failure
            payload '{tool_name: "Bash", agent_id: "o1", agent_type: "guardrails-observer", tool_input: {command: "ls /observer-miss"}, error: "Exit code 2\nerr"}' | hook log-failure
            payload '{tool_name: "Bash", agent_id: "a1", agent_type: "Explore", tool_input: {command: "ls /subagent-miss"}, error: "Exit code 2\nerr"}' | hook log-failure
            got=$(stop done)
            echo "$got" | jq -e '.decision == "block"' > /dev/null
            echo "$got" | jq -e '.reason | contains("changed.txt") and contains("ls /nope") and contains("find /nope") and contains("pytest tests") and contains("Explore Bash: ls /subagent-miss")' > /dev/null
            echo "$got" | jq -e '.reason | (contains("rg foo") or contains("grep foo x") or contains("sleep 9") or contains("observer-miss") or contains("dirty-before")) | not' > /dev/null
            echo "$got" | jq -e '.systemMessage | contains("changed.txt") and contains("ls /nope")' > /dev/null
            echo "$got" | jq -e '.reason | contains("lead with your substantive summary of changes") and contains("quote result lines only for failures, skips, or caveats")' > /dev/null

            # Failures are reported once; a summary naming every file passes.
            got=$(stop 'Changed changed.txt')
            echo "$got" | jq -e 'has("decision") | not' > /dev/null

            # A stop that follows a block never blocks, and still shows failures.
            payload '{tool_name: "Read", tool_input: {file_path: "/x"}, error: "File does not exist."}' | hook log-failure
            got=$(stop done true)
            echo "$got" | jq -e '(has("decision") | not) and (.systemMessage | contains("Read"))' > /dev/null

            # Operators inside quotes, comments and heredoc bodies do not hide a search
            # without hits, nor pass another failed command off as one.
            payload '{}' | hook round-start
            fail "rg 'a|b' quoted-pipe" 1
            fail 'rg \"a;b&c\" quoted-operators' 1
            fail 'rg a\\|b escaped-pipe' 1
            fail "rg 'a\nb|c' quoted-newline" 1
            fail 'rg a \\\n  continued-line' 1
            fail "rg a commented # it's a | b" 1
            fail "cat <<EOF\ndon't | x\nEOF\nrg 'a|b' after-heredoc" 1
            fail "cat <<'END-A' <<B\ndon't\n\tEND-A\nEND-A\nisn't, won't\nB\nrg 'a|b' after-heredocs" 1
            fail "git commit -m \\\"\$(cat <<'EOF'\nfix(x): say \\\"don't | a\\\"\nEOF\n)\\\" || true\nrg 'a|b' after-message" 1
            [ -z "$(stop done)" ]
            fail "git commit -m \\\"\$(cat <<'EOF'\nfix(x): reject \\\"a; rg b\\\" input\nEOF\n)\\\"" 1
            fail "python3 -c 'x; grep quoted-code'" 1
            fail "rg 'a|b' piped | head" 1
            fail "rg 'a|b' listed; make listed" 1
            fail "make commented # ; rg foo" 1
            fail "make commented;# ; rg foo" 1
            fail "python3 - <<EOF\nimport heredoc\ngrep foo\nEOF" 1
            fail "rg 'a|b' bad-path" 2
            stop done | jq -e '.decision == "block" and (.systemMessage | contains("Failed tool calls this round (8)"))' > /dev/null

            # A status that is a command's documented answer is no failure; any other
            # status of the same command, and that status from another command, is.
            payload '{}' | hook round-start
            for call in "8 gh pr checks 12 --repo o/r" "1 cmp a b" "1 pgrep -f daemon" "1 which tool" "1 command -v tool" \
              "1 git -C sub --no-pager diff --quiet" "1 git merge-base --is-ancestor a b" "1 git check-ignore -q f" \
              "1 cd sub && rg foo" "1 make; cd sub && echo x && rg foo" "1 rg foo && git diff --quiet" "1 make || rg foo" \
              "1 cat log | rg foo" "1 cd sub && cat log | rg foo" "1 (cd sub && rg foo)" "1 (cd sub; rg foo)" "1 diff <(sort a | uniq) <(sort b)" "1 rg \`ls | head -1\` x" "1 cd sub &&\n rg foo" \
              "1 hits=\$(git ls-files | rg foo)" "1 cd sub && hits=\\\"\$(rg foo)\\\"" \
              "1 test -f x && echo yes" "1 set -eu; cd sub; cmp a b" "1 [ -d x ] || exit 1; cmp a b" \
              "1 f=src/a && rg foo \\\"\$f\\\"" "1 cd sub && (cd x; rg foo)" "1 (make; rg foo) && cd x" "1 hits=\$(rg foo) # comment" \
              "1 [[ -f x ]] && echo yes" "1 [[ -f x && -f y ]]" "1 LC_ALL=C grep foo f" "1 [ -d x ] && exit 0; cmp a b" \
              "1 git add -N .; git diff --exit-code" "1 ls; cat f | rg pipefail" "1 set -e; echo start; hits=\$(rg foo);" "1 exec 2>&1; ls; cmp a b" "1 cd sub || exit 1; git log -3; rg foo" "1 if [ -d a ]; then ls a; fi; [ -f y ]" "1 cat log | LC_ALL=C grep -q foo && echo hit; [ -f y ]" "1 n=\$(git log | grep -c x); [ \$n -gt 3 ]" "1 cd sub && ls; [ -f x ]" "1 if [ -d a ]\nthen\n  ls a\nfi\n[ -f y ]" \
              "1 [ \\\"\$(id -u)\\\" -eq 0 ]" "1 files=(*.log); [ -e \\\"\''${files[0]}\\\" ]" "1 n=\$(gh api graphql -f query=q); [ \$n -gt 0 ]" "1 gh api -X GET x -f q=a; [ -f y ]" "1 n=\$((n+1)) && rg foo" "1 awk '{print \$2}' f; cd sub || exit 1; [ -f y ]" \
              "1 files=(a.log b.log); [ -e \\\"\''${files[0]}\\\" ]" "1 v=\$(awk '{print \$2; exit 0}' f); [ -n \\\"\$v\\\" ]" "1 root=\$(git rev-parse --show-toplevel) && rg foo \\\"\$root\\\"" "1 echo '\$(make)'; [ -f y ]" \
              "1 cat <<'EOF'\n\$(make)\nEOF\n[ -f y ]" \
              "1 i=0; for f in a b; do i=\$((i+1)); echo \$i; done; [ -f y ]" "1 rg foo; echo \$?; [ -f y ]" "1 ls -la; git status --short; test -f y" "1 while read -r f; do echo \$f; done < list; [ -f y ]" "1 (cd x; ls) > log 2>&1; [ -f y ]" "1 f=a && ls; [ -f \$f ]" "1 grep -q foo x && echo hit; [ -f y ]" \
              "1 (git log && git status) | rg foo" "1 (make && ls) 2>&1 | rg foo" \
              "1 for f in a b; do rg foo \$f; done" "1 { cd sub; rg foo; }" "1 while read -r f; do rg foo \$f; done < list" "1 n=\$(rg -c x f); [ \$n -gt 3 ] && echo many" "1 set -o pipefail; rg foo | head" "8 set -o pipefail; gh pr checks 12 | tail -20" \
              "1 STATUS=\$(gh pr view 12); [ \\\"\$STATUS\\\" = MERGED ]" "1 status=x; [ \$status = y ]" "1 cd x && f=a && [ -f \$f ]" \
              "1 if [ ! -d x ]; then exit 2; fi; rg foo" "8 sleep 60 && gh pr checks 12" "8 git push && gh pr checks 12"; do
              fail "''${call#* }" "''${call%% *}"
            done
            payload '{tool_name: "Bash", tool_input: {command: "set -o pipefail; cat log | rg foo"}, error: "Exit code 1"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "[ -d x ] || { echo missing; exit 1; }; rg foo"}, error: "Exit code 1"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "set -euo pipefail; d=$(mktemp -d); git log | rg foo"}, error: "Exit code 1"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "set -o pipefail; v=$(curl -s x); rg foo"}, error: "Exit code 1"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "set -e; git fetch -q; rg foo"}, error: "Exit code 1"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "set -o pipefail; ps -ef | grep daemon"}, error: "Exit code 1"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "cat post.md; [ -f y ]"}, error: "Exit code 1\nhead: main\ndate: 2026-01-01"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "grep -r foo .; [ -f y ]"}, error: "Exit code 1\ngrep: ./a.bin: binary file matches"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "grep -R foo .; [ -f y ]"}, error: "Exit code 1\ngrep: ./result: warning: recursive directory loop"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "set -o pipefail; git fetch -q; (cd x; ls) > files.log; rg foo"}, error: "Exit code 1"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "set -e; cd sub; make 2>&1 | rg warning"}, error: "Exit code 1"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "set -e; pushd sub >/dev/null; popd >/dev/null; rg foo"}, error: "Exit code 1"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "cat config.yml; rg foo"}, error: "Exit code 1\nhead: main"}' | hook log-failure
            [ -z "$(stop done)" ]
            for call in "1 gh pr checks 12" "8 gh pr view 12" "8 gh pr checks 12; make" "2 cmp a b" "128 git merge-base --is-ancestor a b" \
              "1 git merge-base a b" "1 git -C sub push" "1 command tool" "3 systemctl is-active u" "1 systemctl is-failed u" \
              "1 pgrep -F /no/pid x" "1 pgrep -f --pidfile=/no/pid x" "1 make && rg foo" "1 cd sub && make && git diff --stat" "1 cd sub && make" \
              "1 make && cat log | rg foo" "1 make &&\n rg foo" "1 (make && rg foo)" "1 make && (cd sub; rg foo)" "1 make && (cd sub\n rg foo)" \
              "1 set -o pipefail; cat /nope | cmp - b" "1 make > >(tee log | rg foo)" "1 make \`x; rg foo\`" \
              "1 out=\$(make)" "1 set -o pipefail; out=\$(cat /nope | cmp - b)" "1 set -o pipefail; cat /nope | out=\$(cmp a b)" "1 make && hits=\$(rg foo)" "1 out=\\\"\$(rg foo)\$(make)\\\"" \
              "1 set -euo pipefail; make; cmp a b" "1 set -o errexit\nmake\ncmp a b" "1 make || exit 1; cmp a b" "1 make && echo ok" "1 cd sub && echo ok" \
              "1 f=\$(make) && rg foo" "1 f=\\\"x \$(make)\\\" && rg foo" "1 cd /nope 2>/dev/null && rg foo" "1 cd /nope &>/dev/null && rg foo" \
              "1 cd /nope >/dev/null 2>&1 && rg foo" "1 make && cat log | (cd sub; cmp a b)" "1 (rg foo; make) && rg foo" \
              "1 out=\$(make) # out=\$(rg foo)" "1 LC_ALL=C make" \
              "1 set -o pipefail; (rg foo && make) | cmp - b" "1 make && (cd x && ls) | rg foo" "1 set -e; out=\$(make); out=\$(rg foo)" "1 set -e -o posix; out=\$(make; cmp a b)" "1 exec make; cmp a b" "1 set -o pipefail -e; make; cmp a b" \
              "1 bad=\$(for t in a b; do make \$t >/dev/null 2>&1 || echo \$t; done); [ -z \\\"\$bad\\\" ] && echo PASS" "1 r=\$(make 2>&1 >/dev/null && echo ok); [ \\\"\$r\\\" = ok ] && echo PASS" \
              "1 make || touch failed; [ ! -e failed ] && echo PASS" "1 ok=1; make || unset ok; [ -n \\\"\$ok\\\" ] && echo PASS" "1 if make; then touch ok; fi; [ -e ok ]" \
              "1 cd sub 2>/dev/null || exit 1; ls; cmp a b" "1 mkdir -p x && cd x || exit 1; cmp a b" \
              "1 [ \\\"\$(make 2>&1 >/dev/null && echo ok)\\\" = ok ] && echo PASS" "1 n=\$(pytest -q 2>&1 | grep -c FAILED); [ \$n -eq 0 ] && echo PASS" "1 [ -z \\\"\$(make 2>&1 | grep error)\\\" ]" \
              "1 make | grep -q ok && touch ok; [ -e ok ]" "1 bad=\$(for t in a b; do if ! make \$t >/dev/null 2>&1; then echo \$t; fi; done); [ -z \\\"\$bad\\\" ] && echo PASS" \
              "1 if [ -d x ]; then if make; then touch ok; fi; fi; [ -e ok ] && echo PASS" \
              "1 errors=\$(ruff check . 2>&1); [ -z \\\"\$errors\\\" ] && echo PASS" "1 gh pr checks 12; [ \$? -eq 0 ] && echo green" \
              "1 jq -e .x f; [ \$? = 0 ]" "1 mkdir /srv/x || failed=1; [ -z \\\"\$failed\\\" ] && echo PASS" "1 sed -i s/a/b/ x; [ \$? -eq 0 ] && echo PASS" "1 awk '\$3 > 80 {bad=1} END {exit bad}' f; [ \$? -eq 0 ] && echo PASS" "1 gh api -X PUT x >/dev/null 2>&1 && ok=1; [ -n \\\"\$ok\\\" ] && echo merged" "1 sort --check=quiet f; [ \$? -eq 0 ] && echo PASS" "1 awk 'END {exit(bad)}' f; [ \$? -eq 0 ] && echo PASS" "1 gh pr view 12 >/dev/null 2>&1 && ok=1; [ -n \\\"\$ok\\\" ] && echo PASS" "1 awk -f check.awk f; [ \$? -eq 0 ] && echo PASS" "1 out=\$((cd sub && make) 2>&1) && rg foo" "1 out=\\\"\$((cd sub && make) 2>&1)\\\"; [ -z \\\"\$out\\\" ] && echo PASS" "1 [ \\\"\`make\`\\\" = ok ] && echo PASS" "1 f=\$(readlink x) && rg foo" "1 cat <<EOF\n\$(make)\nEOF\n[ -f y ]" "1 out=\`echo \$(make)\`; [ -n \\\"\$out\\\" ]" "1 v=\$(awk 'BEGIN {exit 1}') && rg foo f" "1 [ -z \\\"\`make -j\$(nproc)\`\\\" ] && echo PASS" "1 p=\$(ps -p 9 -o comm=) && rg foo f" "1 u=\$(id -u bob) && rg foo f" "1 out=\$((cd a && make) && (cd b && make)); [ -z \\\"\$out\\\" ] && echo PASS" "1 v=\$(cat x 2>&1) && rg foo" "1 awk 'BEGIN {exit 0+1}' f; [ \$? -eq 0 ] && echo PASS" "1 out=\`echo \\\\\`make\\\\\`\`; [ -n \\\"\$out\\\" ] && echo PASS" "1 git branch -d x; [ \$? -eq 0 ] && echo PASS" \
              "1 n=0; until curl -sf localhost >/dev/null; do n=\$((n+1)); [ \$n -ge 30 ] && break; done; [ \$n -lt 30 ]" \
              "1 read -r n < <(pytest -q 2>&1 | grep -c FAILED); [ \$n -eq 0 ]" "1 if make | grep -q ok; then touch ok; fi; [ -e ok ]" "1 if ! make; then touch bad; fi; [ ! -e bad ]" "1 r=\`make && echo ok\`; [ \\\"\$r\\\" = ok ]" "1 [ -z \\\"\$(for t in a b; do make \$t || echo \$t; done)\\\" ]" \
              "1 make; if true; then exit 1; fi; cmp a b" \
              "1 bad=(); for t in a b; do make \$t || bad+=(\\\"\$t\\\"); done; [ \''${#bad[@]} -eq 0 ] && echo PASS" "1 make || let n+=1; [ \$n = 0 ]" \
              "1 n=0; for t in a b; do make \$t || { echo x; ((n++)); }; done; [ \$n -eq 0 ] && echo PASS" "1 if make; then echo built; ok=1; fi; [ -n \\\"\$ok\\\" ] && echo PASS" \
              "1 (cd /nope) 2>/dev/null && rg foo" \
              "1 make; [ \$? -eq 0 ] && echo PASS" "1 make; rc=\$?; tail log; [ \$rc -eq 0 ] && echo ok" "1 make; [[ \\\"\$?\\\" -eq 0 ]]" \
              "1 make; [ \$? -eq 0 ] || exit 1; cmp a b" "1 grep -q FAIL log && echo failed && exit 1" "1 [ -s errors.txt ] && exit 1; cmp a b" \
              "1 failed=0; make || failed=1; [ \$failed -eq 0 ] && echo PASS" "1 make && ok=1; [ -n \\\"\$ok\\\" ] && echo PASS" \
              "1 n=0; for t in a b; do make \$t || { echo x; n=1; }; done; [ \$n = 0 ]" "1 if make; then ok=1; fi; [ -n \\\"\$ok\\\" ]" \
              "1 make && { cat a; cat b; } | rg foo" "1 make && for f in *.log; do cat \$f; done | rg foo" "1 set -o pipefail; make | tail" "1 sleep x && cmp a b" "1 (make)<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<" \
              "1 echo failed; exit 1; cmp a b" "1 if [ -s errors.txt ]; then exit 1; fi; cmp a b"; do
              fail "''${call#* }" "''${call%% *}"
            done
            # Setup that fails also exits 1, but then the search never ran.
            for message in "bash: line 1: cd: /missing: No such file or directory" "zsh:cd:1: no such file or directory: /missing" \
              "error: Could not access '/nope/f'" "/bin/bash: line 1: /nope/f: No such file or directory" "(eval):1: no such file or directory: /nope/f" \
              "checking bash: line 1: cd: /missing: No such file or directory"; do
              payload "{tool_name: \"Bash\", tool_input: {command: \"cd /missing && echo x > /nope/f && rg foo\"}, error: \"Exit code 1\n$message\"}" | hook log-failure
            done
            payload '{tool_name: "Bash", tool_input: {command: "set -o pipefail; cmp a b | head /nope"}, error: "Exit code 1\nhead: cannot open /nope for reading: No such file or directory"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "[ \"$(gh pr view 12 -q .state)\" = MERGED ] && echo merged"}, error: "Exit code 1\nerror connecting to api.github.com"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "printf x; v=$(cat f) && rg foo"}, error: "Exit code 1\nxcat: f: No such file or directory"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "v=$(pwd -P) && rg foo"}, error: "Exit code 1\npwd: error retrieving current directory: getcwd: cannot access parent directories: No such file or directory"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "v=$(ls x) && rg foo"}, error: "Exit code 1\n\"x\": No such file or directory (os error 2)"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "n=$(ls x | wc -l); [ $n -gt 0 ]"}, error: "Exit code 1\n\"x\": No such file or directory (os error 2)"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "hits=$(grep -E \"foo(\" f); [ -n \"$hits\" ] && echo found"}, error: "Exit code 1\ngrep: Unmatched ( or \\\\("}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "[ \"$(gh pr view 12 -q .state)\" = MERGED ] && echo merged"}, error: "Exit code 1\nno pull requests found for branch \"x\""}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "[ \"$(gh pr view 12 -q .state)\" = MERGED ] && echo merged"}, error: "Exit code 1\nPost \"https://api.github.com/graphql\": i/o timeout"}' | hook log-failure
            payload '{tool_name: "Bash", tool_input: {command: "n=$(cat missing.txt | wc -l); [ $n -gt 0 ] && echo ok"}, error: "Exit code 1\ncat: missing.txt: No such file or directory"}' | hook log-failure
            # Nothing was printed, because the failure went to a file, a pipe or a variable.
            for command in "make >build.log 2>&1 || exit 1; cmp a b" \
              "set -e; make >build.log 2>&1; grep -q ready build.log && echo ok" \
              "set -o pipefail; pytest -q 2>&1 | grep -q passed && echo PASS" \
              "set -e; pytest -q > test.log; grep -q passed test.log && echo ok" \
              "tsc > tsc.log || exit 1; cmp a b" \
              "gh pr checks 12 > checks.log || exit 1; cmp a b" \
              "set -euo pipefail; pytest -q | tail -1 > summary.txt; grep -q passed summary.txt && echo ok" \
              "v=\$(git rev-parse -q --verify x) && rg foo" \
              "set -e; exec > test.log; pytest -q; cmp a b" "awk 'END {exit bad}' f > o || exit 1; cmp a b" \
              "set -euo pipefail; if [ -d tests ]; then pytest -q; fi | tail -1 > summary.txt; grep -q passed summary.txt && echo ok" \
              "set -e; if [ -d tests ]; then pytest -q tests; fi > test.log; grep -q passed test.log && echo ok" \
              "set -e; { ruff check .; pytest -q; } > checks.log; grep -q passed checks.log && echo ok" \
              "out=\$(pytest -q 2>&1) || exit 1; cmp a b"; do
              payload "{tool_name: \"Bash\", tool_input: {command: \"$command\"}, error: \"Exit code 1\"}" | hook log-failure
            done
            stop done | jq -e '.decision == "block" and (.systemMessage | contains("Failed tool calls this round (146)"))' > /dev/null

            # A failure shows the line that names the error, not a banner or a bare "Traceback".
            failed() { payload "{tool_name: \"Bash\", tool_input: {command: \"$1\"}, error: \"$2\"}" | hook log-failure; }
            payload '{}' | hook round-start
            failed 'python3 a.py' 'Exit code 1\nloading\nTraceback (most recent call last):\n  File \"a.py\", line 1, in <module>\n    raise ValueError\nqueue.Empty: no items\ncleanup done'
            failed 'pip install p' 'Exit code 1\nbuilding\n  Traceback (most recent call last):\n    File \"b.py\", line 1, in <module>\n  mod.Missing: no x\nnote: see the log'
            failed 'nix build' 'Exit code 1\nwarning: dirty\n\u001b[31;1merror:\u001b[0m builder failed\n  see the log'
            failed 'tool.sh' 'Exit code 3\n== tool 1.0 ==\ndisk quota exceeded\n'
            failed 'silent' 'Exit code 4'
            failed 'python3 -m unittest' 'Exit code 1\nTraceback (most recent call last):\n  File \"t.py\", line 5, in test_a\nAssertionError: 1 != 2\n\nRan 1 test in 0.001s\n\nFAILED (failures=1)'
            failed 'npm install' 'Exit code 1\nnpm error code E404\nnpm error 404 Not Found\nnpm error A complete log of this run can be found in: /x.log'
            failed 'cargo run' 'Exit code 101\nthread main panicked at src/main.rs:2:5:\nindex out of bounds\nnote: run with a backtrace'
            failed 'cargo build' 'Exit code 101\nerror[E0308]: mismatched types\nerror: could not compile `x` (bin \"x\") due to 1 previous error'
            failed 'cargo test' 'Exit code 101\nthread main panicked at src/lib.rs:2:5:\nleft != right\nthread b panicked at src/lib.rs:9:2:\npoisoned\nerror: test failed, to rerun pass `--lib`'
            failed 'nix build top' 'Exit code 1\nerror: Cannot build foo.drv.\n       Reason: builder failed with exit code 3.\nerror: Cannot build top.drv.\n       Reason: 1 dependency failed.'
            failed 'grep --nope' 'Exit code 2\ngrep: unrecognized option --nope\nUsage: grep [OPTION]...\nTry grep --help for more information.'
            failed 'bad syntax' 'Exit code 2\nbash: -c: line 1: syntax error near unexpected token `)`\nbash: -c: line 1: `echo )`'
            failed 'unit start' 'Exit code 1\nFailed to connect to bus, retrying\nFailed to start foo.service: not found.'
            failed 'pytest log' 'Exit code 1\nTraceback (most recent call last):\n  File \"b.py\", line 1, in f\nValueError: handled\nFAILED t.py::test_a[a b] - AssertionError: 1 == 2'
            failed 'nix build retry' 'Exit code 1\nwarning: error: unable to download x; retrying\nerror: Cannot build bar.drv.\nerror: Recipe `t` failed on line 2 with exit code 1\nfailed fixtures: a'
            failed 'pip wheel' 'Exit code 1\nTraceback (most recent call last):\n  File \"s.py\", line 1, in f\nModuleNotFoundError: No module named x\nERROR: Failed to build p when getting requirements to build wheel'
            failed 'unittest diff' 'Exit code 1\nTraceback (most recent call last):\n  File \"t.py\", line 5, in test_a\nAssertionError: a != b\n- error: a\n+ error: b\nFAILED (failures=1)'
            failed 'pytest slow' 'Exit code 143\nCommand timed out after 2m 0s\ntest_a PASSED'
            payload '{tool_name: "Edit", tool_input: {file_path: "/e"}, error: "String not found.\nerror: file text"}' | hook log-failure
            got=$(stop done)
            echo "$got" | jq -e '.decision == "block" and (.reason | contains("python3 a.py -> queue.Empty: no items\n") and contains("pip install p -> mod.Missing: no x\n") and contains("nix build -> error: builder failed\n") and contains("tool.sh -> disk quota exceeded\n") and contains("silent -> Exit code 4\n") and contains("unittest -> AssertionError: 1 != 2\n") and contains("npm install -> npm error code E404\n") and contains("cargo run -> index out of bounds\n") and contains("cargo build -> error[E0308]: mismatched types\n") and contains("cargo test -> left != right\n") and contains("nix build top -> error: Cannot build foo.drv.\n") and contains("grep --nope -> grep: unrecognized option --nope\n") and contains("bad syntax -> bash: -c: line 1: syntax error near") and contains("unit start -> Failed to start foo.service: not found.\n") and contains("pytest log -> FAILED t.py::test_a[a b] - AssertionError: 1 == 2\n") and contains("nix build retry -> error: Cannot build bar.drv.\n") and contains("pip wheel -> ModuleNotFoundError: No module named x\n") and contains("unittest diff -> AssertionError: a != b\n") and contains("pytest slow -> Command timed out after 2m 0s\n") and contains("/e -> String not found.\n"))' > /dev/null

            # Edits to a file already dirty, renames and commits are all listed.
            payload '{}' | hook round-start
            echo more >> "$repo/dirty-before.txt"
            git -C "$repo" mv old.txt renamed.txt
            echo c > "$repo/committed.txt"
            git -C "$repo" add committed.txt
            commit -m c
            got=$(stop done)
            echo "$got" | jq -e '.reason | contains("dirty-before.txt") and contains("old.txt") and contains("renamed.txt") and contains("committed.txt")' > /dev/null
            stop done true > /dev/null

            # A subagent prompt from elsewhere keeps the main round's snapshot.
            payload '{}' | hook round-start
            echo sub > "$repo/main-change.txt"
            jq -nc '{session_id: "s", cwd: "/", agent_id: "a1"}' | hook round-start
            stop done | jq -e '.reason | contains("main-change.txt")' > /dev/null
            stop done true > /dev/null

            # A file too large to hash still shows as changed.
            head -c 2097152 /dev/zero > "$repo/big.bin"
            payload '{}' | hook round-start
            echo more >> "$repo/big.bin"
            stop done | jq -e '.reason | contains("big.bin")' > /dev/null
            stop done true > /dev/null

            # A large untracked directory collapses early without hiding small untracked dirs or later files.
            mkdir -p "$repo/aaa-untracked" "$repo/small-untracked"
            python3 -c '
            from pathlib import Path
            import sys
            root = Path(sys.argv[1])
            for i in range(205):
                (root / f"f{i:03d}.txt").write_text("x\n", encoding="utf-8")
            ' "$repo/aaa-untracked"
            payload '{}' | hook round-start
            jq -e '.starts.main.files["aaa-untracked/"] == "tree:>200"' "$ROUND_REPORT_SCRATCH/sessions/s/hooks/round-report/state.json" > /dev/null
            jq -e '.starts.main.files | has("aaa-untracked/f000.txt") | not' "$ROUND_REPORT_SCRATCH/sessions/s/hooks/round-report/state.json" > /dev/null
            echo real > "$repo/zzz-real.txt"
            echo sub > "$repo/small-untracked/new.txt"
            got=$(stop done)
            echo "$got" | jq -e '.reason | contains("zzz-real.txt") and contains("small-untracked/new.txt") and (contains("aaa-untracked") | not)' > /dev/null
            stop done true > /dev/null
            rm -rf "$repo/aaa-untracked" "$repo/small-untracked" "$repo/zzz-real.txt"

            # Ignored files inside an untracked directory never count.
            printf '__pycache__/\n' > "$repo/.git/info/exclude"
            mkdir -p "$repo/tools"
            echo x > "$repo/tools/run.py"
            payload '{}' | hook round-start
            mkdir -p "$repo/tools/__pycache__"
            echo b > "$repo/tools/__pycache__/run.pyc"
            [ -z "$(stop done)" ]
            rm -rf "$repo/tools"

            # Untracked files the cap window drops or shifts past at round end are not reported.
            for i in $(seq 100 699); do : > "$repo/u$i"; done
            payload '{}' | hook round-start
            echo new > "$repo/a0new"
            stop done | jq -e '.systemMessage | contains("Files changed this round (1)") and contains("a0new")' > /dev/null
            stop done true > /dev/null
            rm -f "$repo/a0new"
            payload '{}' | hook round-start
            rm "$repo/u100"
            got=$(stop done)
            echo "$got" | jq -e '.systemMessage | contains("Files changed this round (1)") and contains("u100")' > /dev/null
            echo "$got" | jq -e '.reason | contains("u100") and (contains("u600") | not)' > /dev/null
            stop done true > /dev/null
            rm -f "$repo"/u*

            # A collapsed untracked directory pushed past UNTRACKED_CAP is not flagged, while deleting it is.
            python3 -c '
            from pathlib import Path
            import sys
            repo = Path(sys.argv[1])
            for i in range(490):
                (repo / f"u{i:03d}").write_text("", encoding="utf-8")
            big = repo / "zzz-big"
            big.mkdir()
            for i in range(205):
                (big / f"f{i:03d}.txt").write_text("x\n", encoding="utf-8")
            ' "$repo"
            payload '{}' | hook round-start
            jq -e '.starts.main.files["zzz-big/"] == "tree:>200"' "$ROUND_REPORT_SCRATCH/sessions/s/hooks/round-report/state.json" > /dev/null
            for i in $(seq -w 0 9); do echo new > "$repo/a''${i}new"; done
            got=$(stop 'Created a0new a1new a2new a3new a4new a5new a6new a7new a8new a9new.')
            echo "$got" | jq -e '(has("decision") | not) and (.systemMessage | contains("Files changed this round (10)") and contains("a0new") and (contains("zzz-big") | not))' > /dev/null
            rm -f "$repo"/a*new
            payload '{}' | hook round-start
            rm -rf "$repo/zzz-big"
            got=$(stop done)
            echo "$got" | jq -e '.decision == "block" and (.reason | contains("zzz-big/"))' > /dev/null
            stop done true > /dev/null
            rm -f "$repo"/u*

            # A stalled git ls-files scan in untracked_members times out cleanly.
            stub_bin=$PWD/stub-bin
            mkdir -p "$stub_bin"
            real_git=$(command -v git)
            cat > "$stub_bin/git" <<EOF
            #!$(command -v bash)
            for arg in "\$@"; do
              if [ "\$arg" = "ls-files" ]; then
                exec sleep 30
              fi
            done
            exec "$real_git" "\$@"
            EOF
            chmod +x "$stub_bin/git"
            PATH="$stub_bin:$PATH" python3 -c '
            import importlib.util, sys, time
            from pathlib import Path
            spec = importlib.util.spec_from_file_location("round_report", sys.argv[2])
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            mod.GIT_TIMEOUT_S = 0.2
            started = time.monotonic()
            assert mod.untracked_members(Path(sys.argv[1]), "slow/") is None
            assert time.monotonic() - started < 2.0
            ' "$repo" "$roundReport"

            # Staging an already-modified file is detected; interrupted failures do
            # not carry over to the next round; substring paths do not satisfy short names;
            # ./, ~/, repo-rooted absolute, and file:// paths satisfy them, while mismatched prefixes do not.
            echo stage-me > "$repo/app.py"
            mkdir -p "$repo/tests"
            echo test > "$repo/tests/test_app.py"
            git -C "$repo" add app.py tests/test_app.py
            commit -m add-app
            echo edit >> "$repo/app.py"
            fail 'interrupted-prev-round' 2
            payload '{}' | hook round-start
            git -C "$repo" add app.py
            echo edit2 >> "$repo/tests/test_app.py"
            got=$(stop 'Updated tests/test_app.py.')
            echo "$got" | jq -e '.decision == "block"' > /dev/null
            echo "$got" | jq -e '.reason | contains("app.py") and (contains("tests/test_app.py") | not) and (contains("interrupted-prev-round") | not)' > /dev/null
            HOME=$PWD stop "Updated ~/other/app.py and /other$repo/app.py and ./tests/test_app.py." | jq -e '.decision == "block" and (.reason | split("\n") | index("    app.py") and (index("    tests/test_app.py") | not))' > /dev/null
            stop "Updated $repo/app.py:12." | jq -e '.decision == "block" and (.reason | split("\n") | index("    tests/test_app.py") and (index("    app.py") | not))' > /dev/null
            HOME=$PWD stop "Updated ~/repo/app.py:12 and [test_app.py](file://$repo/tests/test_app.py#L1)." | jq -e 'has("decision") | not' > /dev/null

            # A changed submodule is named by its own path or by one inside it; a plain
            # directory, a similar name or a path that only contains the name does not count.
            git init -q sub-origin
            git -C sub-origin -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
            git -C "$repo" -c protocol.file.allow=always submodule --quiet add "$PWD/sub-origin" sub
            commit -m add-submodule -- .gitmodules sub
            for reply in "Edited sub/file.txt." "Edited $repo/sub/file.txt:3." "Edited sub/." "Edited sub." "Edited subs/file.txt." "Edited other/sub/file.txt." "Edited sub-x/file.txt."; do
              payload '{}' | hook round-start
              echo x > "$repo/sub/f$RANDOM$RANDOM.txt"
              case $reply in
                *subs/* | *other/* | *sub-x/*) stop "$reply" | jq -e '.decision == "block" and (.reason | contains("    sub"))' > /dev/null ;;
                *) stop "$reply" | jq -e '(has("decision") | not) and (.systemMessage | contains("  sub"))' > /dev/null ;;
              esac
            done
            stop done true > /dev/null

            # So do the files and commits that changed inside it this round, whether the
            # submodule was clean or dirty before, but not an older commit or another file.
            inSub() { git -C "$repo/sub" -c user.name=t -c user.email=t@t "$@"; }
            mkdir -p "$repo/sub/lib"
            for change in 'Updated lib/one.nix.' 'Pushed COMMIT.' 'Updated lib/two.nix.' 'Built on OLD.' 'Updated one.nix.' done; do
              old=$(inSub rev-parse HEAD)
              payload '{}' | hook round-start
              echo "$change" > "$repo/sub/lib/one.nix"
              inSub add -A
              inSub commit -q -m "$change"
              new=$(inSub rev-parse --short HEAD)
              reply=''${change/COMMIT/$new}
              got=$(stop "''${reply/OLD/$old}")
              case $change in
                *lib/one* | *COMMIT*) echo "$got" | jq -e '(has("decision") | not) and (.systemMessage | contains("  sub"))' > /dev/null ;;
                *) echo "$got" | jq -e '.decision == "block" and (.reason | contains("    sub"))' > /dev/null ;;
              esac
            done
            stop done true > /dev/null
            commit -m pin-submodule -- sub
            payload '{}' | hook round-start
            echo clean-start > "$repo/sub/lib/one.nix"
            inSub commit -q -a -m clean-start
            stop "Pushed $(inSub rev-parse --short HEAD)." | jq -e 'has("decision") | not' > /dev/null

            # A file in a new directory counts, one that was dirty before and did not change does not.
            for reply in "Added new/deep.txt." "Checked old.txt."; do
              echo old > "$repo/sub/old.txt"
              payload '{}' | hook round-start
              mkdir -p "$repo/sub/new"
              echo "$reply" > "$repo/sub/new/deep.txt"
              case $reply in
                *deep*) stop "$reply" | jq -e 'has("decision") | not' > /dev/null ;;
                *) stop "$reply" | jq -e '.decision == "block" and (.reason | contains("    sub"))' > /dev/null ;;
              esac
              rm -r "$repo/sub/new"
            done
            stop done true > /dev/null

            # A name shared with a changed outer file accounts for the outer file only.
            payload '{}' | hook round-start
            echo outer > "$repo/shared.txt"
            echo inner > "$repo/sub/shared.txt"
            stop 'Updated shared.txt.' | jq -e '.decision == "block" and (.reason | split("\n") | map(select(startswith("    "))) == ["    sub"])' > /dev/null
            stop 'Updated shared.txt and sub/shared.txt.' | jq -e 'has("decision") | not' > /dev/null

            # A second edit to a file that is already dirty inside it counts too.
            payload '{}' | hook round-start
            [ -z "$(stop done)" ]
            payload '{}' | hook round-start
            echo inner-again > "$repo/sub/shared.txt"
            stop done | jq -e '.decision == "block" and (.reason | contains("    sub"))' > /dev/null
            stop done true > /dev/null

            # A file name that changed in two nested repositories accounts for neither.
            for name in one two; do git init -q "$repo/$name"; done
            payload '{}' | hook round-start
            for name in one two; do echo x > "$repo/$name/README.md"; done
            stop 'Updated README.md.' | jq -e '.reason | contains("    one/") and contains("    two/")' > /dev/null
            stop 'Updated one/README.md and two/README.md.' | jq -e 'has("decision") | not' > /dev/null
            rm -rf "$repo/one" "$repo/two"

            # A repository's first commit has nothing before it to compare with.
            for reply in FILE COMMIT neither; do
              git init -q "$repo/fresh"
              payload '{}' | hook round-start
              echo x > "$repo/fresh/created.txt"
              git -C "$repo/fresh" add created.txt
              git -C "$repo/fresh" -c user.name=t -c user.email=t@t commit -q -m first
              said=''${reply/FILE/created.txt}
              got=$(stop "Added ''${said/COMMIT/$(git -C "$repo/fresh" rev-parse --short HEAD)}.")
              if [ "$reply" = neither ]; then
                echo "$got" | jq -e '.decision == "block" and (.reason | contains("    fresh/"))' > /dev/null
              else
                echo "$got" | jq -e '(has("decision") | not) and (.systemMessage | contains("  fresh/"))' > /dev/null
              fi
              rm -rf "$repo/fresh"
            done
            stop done true > /dev/null

            # Staging that repository lists it twice, and its files still count.
            git init -q "$repo/fresh"
            git -C "$repo/fresh" -c user.name=t -c user.email=t@t commit -q --allow-empty -m first
            payload '{}' | hook round-start
            echo x > "$repo/fresh/created.txt"
            git -C "$repo" add fresh 2> /dev/null
            stop 'Added created.txt.' | jq -e 'has("decision") | not' > /dev/null
            git -C "$repo" rm -q -f --cached fresh
            # A file it already had does not account for the staging.
            payload '{}' | hook round-start
            git -C "$repo" add fresh 2> /dev/null
            stop 'Checked created.txt.' | jq -e '.decision == "block" and (.reason | contains("    fresh"))' > /dev/null
            stop done true > /dev/null
            git -C "$repo" rm -q -f --cached fresh
            rm -rf "$repo/fresh"

            # Codex rounds are keyed by turn; a stop from another turn sees no snapshot.
            payload '{turn_id: "t1"}' | hook round-start
            echo turn > "$repo/turn.txt"
            [ -z "$(stop done false '{turn_id: "t2"}')" ]
            stop done false '{turn_id: "t1"}' | jq -e '.reason | contains("turn.txt")' > /dev/null

            # A file another session's edit tool left as it is now needs no account from
            # this session; one this session edited, or that changed since, does.
            edited() { jq -nc --arg s "$1" --arg cwd "$repo" "{session_id: \$s, cwd: \$cwd} + $2" | hook log-edit; }
            ln -s "$repo" "$PWD/repo-link"
            payload '{}' | hook round-start
            for f in theirs patched moved ours after shell; do echo "$f" > "$repo/$f.txt"; done
            edited other "{tool_name: \"Write\", tool_input: {file_path: \"$PWD/repo-link/theirs.txt\"}}"
            edited other '{tool_name: "apply_patch", tool_input: {command: "*** Begin Patch\n*** Update File: patched.txt\n+x\n*** Update File: gone.txt\n*** Move to: moved.txt\n*** End Patch"}}'
            edited other '{tool_name: "Edit", tool_input: {file_path: "ours.txt"}}'
            edited other '{tool_name: "Edit", tool_input: {file_path: "after.txt"}}'
            edited s '{tool_name: "Edit", agent_id: "a1", tool_input: {file_path: "ours.txt"}}'
            echo formatted >> "$repo/after.txt"
            # Committing the other session's files moves HEAD without changing who edited them.
            git -C "$repo" add theirs.txt patched.txt
            commit -m theirs -- theirs.txt patched.txt
            got=$(stop done)
            echo "$got" | jq -e '.decision == "block" and (.reason | split("\n") | map(select(startswith("    "))) == ["    after.txt", "    ours.txt", "    shell.txt"])' > /dev/null
            echo "$got" | jq -e '.systemMessage | contains("Files changed this round (3)") and contains("Files another session edited this round (3):\n  moved.txt\n  patched.txt\n  theirs.txt")' > /dev/null
            stop done true > /dev/null

            # With nothing of its own changed, the round ends without a block.
            payload '{}' | hook round-start
            echo again >> "$repo/theirs.txt"
            edited other '{tool_name: "Edit", tool_input: {file_path: "theirs.txt"}}'
            stop done | jq -e '(has("decision") | not) and (.systemMessage | contains("theirs.txt"))' > /dev/null

            # The same holds inside a submodule, unless another file or a commit changed there too.
            for extra in none file commit pin undo; do
              [ "$extra" != pin ] || inSub commit -q --allow-empty -m unpinned
              payload '{}' | hook round-start
              echo "$extra" >> "$repo/sub/shared.txt"
              edited other '{tool_name: "Edit", tool_input: {file_path: "sub/shared.txt"}}'
              case $extra in
                file) echo x > "$repo/sub/own.txt" ;;
                commit) inSub commit -q --allow-empty -m own ;;
                pin) commit -m pin -- sub ;;
                undo) inSub reset -q --soft HEAD~1 ;;
              esac
              got=$(stop done)
              if [ "$extra" = none ]; then
                echo "$got" | jq -e '(has("decision") | not) and (.systemMessage | contains("Files another session edited this round (1):\n  sub"))' > /dev/null
              else
                echo "$got" | jq -e '.decision == "block" and (.reason | contains("    sub"))' > /dev/null
                stop done true > /dev/null
              fi
            done

            # New files past the cap on untracked ones are not listed, so nobody is credited.
            # The cap can be reached before or during the round, or by one directory.
            for case in "501 t-" "497 t-" "201 t-dir/"; do
              mkdir -p "$repo/sub/t-dir"
              for i in $(seq "''${case% *}"); do : > "$repo/sub/''${case#* }$i"; done
              payload '{}' | hook round-start
              echo capped >> "$repo/sub/shared.txt"
              edited other '{tool_name: "Edit", tool_input: {file_path: "sub/shared.txt"}}'
              if [ "''${case#* }" = t-dir/ ]; then echo own > "$repo/sub/t-dir/zzz"; else echo own > "$repo/sub/zzz.txt"; fi
              stop done | jq -e '.decision == "block" and (.reason | contains("    sub"))' > /dev/null
              stop done true > /dev/null
              rm -r "$repo"/sub/t-*
              rm -f "$repo/sub/zzz.txt"
            done

            # Before its first commit, a repository records submodules only in its index.
            for made in nothing commit; do
              git init -q "$PWD/unborn"
              git init -q "$PWD/unborn/sub"
              git -C unborn/sub -c user.name=t -c user.email=t@t commit -q --allow-empty -m first
              git -C unborn add sub 2> /dev/null
              jq -nc --arg cwd "$PWD/unborn" '{session_id: "s", cwd: $cwd}' | hook round-start
              echo x > unborn/sub/shared.txt
              jq -nc --arg cwd "$PWD/unborn" '{session_id: "other", cwd: $cwd, tool_name: "Edit", tool_input: {file_path: "sub/shared.txt"}}' | hook log-edit
              [ "$made" = nothing ] || git -C unborn -c user.name=t -c user.email=t@t commit -q -m first
              got=$(jq -nc --arg cwd "$PWD/unborn" '{session_id: "s", cwd: $cwd, last_assistant_message: "done"}' | hook round-end)
              if [ "$made" = nothing ]; then
                echo "$got" | jq -e '(has("decision") | not) and (.systemMessage | contains("  sub"))' > /dev/null
              else
                echo "$got" | jq -e '.decision == "block" and (.reason | contains("    sub"))' > /dev/null
              fi
              rm -rf unborn
            done

            # A mode change after that edit is this session's to account for.
            payload '{}' | hook round-start
            echo script >> "$repo/theirs.txt"
            edited other '{tool_name: "Edit", tool_input: {file_path: "theirs.txt"}}'
            chmod +x "$repo/theirs.txt"
            stop done | jq -e '.decision == "block" and (.reason | contains("    theirs.txt"))' > /dev/null
            stop done true > /dev/null
            chmod -x "$repo/theirs.txt"

            # An edit from before the round credits nobody, even when the file returns to that state.
            cp "$repo/theirs.txt" theirs-saved
            echo interim >> "$repo/theirs.txt"
            payload '{}' | hook round-start
            cp theirs-saved "$repo/theirs.txt"
            stop done | jq -e '.decision == "block" and (.reason | contains("    theirs.txt"))' > /dev/null
            stop done true > /dev/null

            # An edit through a symlink is an edit of the file it points to.
            echo target > "$repo/target.txt"
            ln -s target.txt "$repo/link.txt"
            payload '{}' | hook round-start
            echo linked >> "$repo/target.txt"
            edited other '{tool_name: "Edit", tool_input: {file_path: "link.txt"}}'
            stop done | jq -e '(has("decision") | not) and (.systemMessage | contains("target.txt"))' > /dev/null

            # The link itself is not, so one this session made stays its own to account for.
            payload '{}' | hook round-start
            ln -sfn theirs.txt "$repo/link.txt"
            echo relinked >> "$repo/theirs.txt"
            edited other '{tool_name: "Edit", tool_input: {file_path: "link.txt"}}'
            stop done | jq -e '.decision == "block" and (.reason | contains("    link.txt")) and (.reason | contains("    theirs.txt") | not)' > /dev/null
            stop done true > /dev/null

            # A log whose file time lags its entries by a few milliseconds still counts.
            payload '{}' | hook round-start
            echo lagging >> "$repo/theirs.txt"
            edited other '{tool_name: "Edit", tool_input: {file_path: "theirs.txt"}}'
            touch -d "@$(jq '.starts.main.time - 0.005' "$ROUND_REPORT_SCRATCH/sessions/s/hooks/round-report/state.json")" \
              "$ROUND_REPORT_SCRATCH/sessions/other/hooks/round-report/edits.jsonl"
            stop done | jq -e 'has("decision") | not' > /dev/null

            # Nothing runs inside CODEX_HOME (Codex memory consolidation).
            CODEX_HOME=$repo
            export CODEX_HOME
            payload '{}' | hook round-start
            echo mem > "$repo/memory.md"
            [ -z "$(stop done)" ]
            edited memories '{tool_name: "Edit", tool_input: {file_path: "memory.md"}}'
            [ ! -e "$ROUND_REPORT_SCRATCH/sessions/memories" ]
            unset CODEX_HOME

            # Outside a repository with nothing failed, the hook stays silent.
            jq -nc '{session_id: "t", cwd: "/"}' | hook round-start
            [ -z "$(jq -nc '{session_id: "t", cwd: "/", stop_hook_active: false}' | hook round-end)" ]

            # A malformed payload reports the hook's own failure instead of raising.
            echo '[]' | hook round-end | jq -e '.systemMessage | startswith("round-report round-end hook failed")' > /dev/null

            # A session id that is not a single path segment inside sessions/ is refused.
            for bad in "../../escape" "." "../sessions/victim" "a/b"; do
              jq -nc --arg s "$bad" '{session_id: $s, cwd: "/"}' | hook round-start | jq -e '.systemMessage | startswith("round-report round-start hook failed")' > /dev/null
            done
            [ ! -e "$PWD/escape" ]
            [ ! -e "$ROUND_REPORT_SCRATCH/sessions/hooks" ]
            [ ! -e "$ROUND_REPORT_SCRATCH/sessions/victim" ]

            # Non-UTF-8 filenames do not break snapshots, nested-repo hashing, or JSON output.
            bad_name=$(printf 'bad\xff')
            touch "$repo/$bad_name"
            mkdir -p "$repo/nested-bad"
            git init -q "$repo/nested-bad"
            touch "$repo/nested-bad/$bad_name"
            start_out=$(payload '{}' | hook round-start)
            [ -z "$start_out" ]
            jq -e '.starts.main.files["nested-bad/"] | startswith("dir:")' "$ROUND_REPORT_SCRATCH/sessions/s/hooks/round-report/state.json" > /dev/null
            [ -z "$(stop done)" ]
            payload '{}' | hook round-start
            echo changed >> "$repo/$bad_name"
            touch "$repo/nested-bad/extra"
            got=$(stop done)
            echo "$got" | jq -e '.decision == "block" and (.systemMessage | startswith("Round report")) and (.systemMessage | contains("bad")) and (.systemMessage | contains("nested-bad/"))' > /dev/null
            python3 -c 'import json, sys; raw = sys.stdin.read(); assert "\\udc" not in raw.lower(); json.loads(raw)' <<< "$got"
            stop done true > /dev/null
            rm -rf "$repo/$bad_name" "$repo/nested-bad"

            # Antigravity payloads, shaped like agy 1.5.23 captures: a turn starts at
            # invocationNum 0, failures come from PostToolUse results, the reply is a
            # Stop continue whose guard is executionNum, and the last response comes
            # from the transcript's current turn.
            conv=af7f2719-1f61-45dc-b471-8f68100367fe
            transcript=$PWD/transcript.jsonl
            agy() { jq -nc --arg cwd "$repo" --arg conv "$conv" --arg tp "$transcript" "{conversationId: \$conv, rootConversationId: \$conv, cwd: \$cwd, transcriptPath: \$tp} + $1"; }
            agyStart() { agy "{hookEventName: \"PreInvocation\", invocationNum: $1, initialNumSteps: 1}" | hook round-start; }
            agyStop() { agy "{hookEventName: \"Stop\", executionNum: $1, terminationReason: \"''${2:-NO_TOOL_CALL}\", continuationActive: false, fullyIdle: true, error: \"\"} + ''${3:-{\}}" | hook round-end; }
            agyRan() { agy "{hookEventName: \"PostToolUse\", error: \"\", toolCall: {id: \"c\", name: \"run_command\", args: {CommandLine: \"$1\", WaitMsBeforeAsync: 5000}}, result: \"Created At: x\\nCompleted At: x\\nCommand exited with code $2.\\n\\nCommand output:\\n$3\\r\\n\"} + ''${4:-{\}}" | hook log-failure; }
            respond() { jq -nc --arg c "$1" '{type: "USER_INPUT", content: "earlier"}, {type: "PLANNER_RESPONSE", content: "Edited agy.txt and agy2.txt."}, {type: "USER_INPUT", content: "go"}, {type: "PLANNER_RESPONSE", content: $c}' > "$transcript"; }
            agyState=$ROUND_REPORT_SCRATCH/sessions/$conv/hooks/round-report

            got=$(agyStart 0)
            [ -z "$got" ]
            echo agy > "$repo/agy.txt"
            got=$(agyRan 'git show nope' 128 'fatal: bad revision')
            [ -z "$got" ]
            agyRan 'rg foo src' 1 "" > /dev/null
            agy '{hookEventName: "PostToolUse", error: "exit status 1", toolCall: {id: "g", name: "run_command", args: {CommandLine: "grep -q x y"}}}' | hook log-failure > /dev/null
            agyRan 'echo ok' 0 ok > /dev/null
            agy '{hookEventName: "PostToolUse", error: "file not found", toolCall: {id: "v", name: "view_file", args: {AbsolutePath: "/nope"}}}' | hook log-failure > /dev/null
            agy '{hookEventName: "PostToolUse", error: "", toolCall: {id: "w", name: "write_file", args: {Path: "/x"}}, result: "Created file."}' | hook log-failure > /dev/null
            [ "$(wc -l < "$agyState/failures.jsonl")" -eq 4 ]
            # A later invocation in the same turn keeps the turn's snapshot.
            agyStart 1 > /dev/null
            respond done
            got=$(agyStop 0)
            echo "$got" | jq -e 'keys == ["decision", "reason"] and .decision == "continue"' > /dev/null
            echo "$got" | jq -e '.reason | startswith("Round report") and contains("agy.txt") and contains("main run_command: git show nope -> fatal: bad revision") and contains("view_file: /nope -> file not found") and (contains("rg foo") | not) and (contains("echo ok") | not)' > /dev/null
            # The continuation's stop reports without sending the agent back again.
            got=$(agyStop 1)
            [ -z "$got" ]
            # continuationActive alone also marks a continuation.
            agyStart 0 > /dev/null
            echo active >> "$repo/agy.txt"
            respond done
            got=$(agyStop 0 NO_TOOL_CALL '{continuationActive: true}')
            [ -z "$got" ]

            # A turn whose reply names its files ends silently.
            agyStart 0 > /dev/null
            echo agy2 > "$repo/agy2.txt"
            respond 'Changed agy2.txt.'
            got=$(agyStop 0)
            [ -z "$got" ]

            # Only the current turn's reply counts: an earlier turn naming the file does not.
            agyStart 0 > /dev/null
            echo again >> "$repo/agy.txt"
            jq -nc '{type: "USER_INPUT", content: "a"}, {type: "PLANNER_RESPONSE", content: "Edited agy.txt."}, {type: "USER_INPUT", content: "b"}, {type: "PLANNER_RESPONSE", tool_calls: [{name: "write_file"}]}' > "$transcript"
            agyStop 0 | jq -e '.decision == "continue" and (.reason | contains("    agy.txt"))' > /dev/null
            agyStop 1 > /dev/null

            # Only the newest response counts: a progress note naming the file does not.
            agyStart 0 > /dev/null
            echo progress >> "$repo/agy.txt"
            jq -nc '{type: "USER_INPUT", content: "b"}, {type: "PLANNER_RESPONSE", content: "Editing agy.txt now.", tool_calls: [{name: "write_file"}]}, {type: "GENERIC", content: "x"}, {type: "PLANNER_RESPONSE", content: ""}' > "$transcript"
            agyStop 0 | jq -e '.decision == "continue" and (.reason | contains("    agy.txt"))' > /dev/null
            agyStop 1 > /dev/null

            # A canceled or failed turn is never sent back, and does not read the
            # transcript, which cancellation can leave truncated.
            for reason in USER_CANCELED ERROR MAX_INVOCATIONS; do
              agyStart 0 > /dev/null
              echo "$reason" >> "$repo/agy.txt"
              printf '%s\n' '{"type":"USER_INPUT","content":"go"}' '{"type":"PLANNER_RES' > "$transcript"
              got=$(agyStop 0 "$reason")
              [ -z "$got" ]
            done

            # A status-like line in command output, or a command still running, is no failure.
            agyRan 'cat build.log' 0 'Command exited with code 1.' > /dev/null
            agy '{hookEventName: "PostToolUse", error: "", toolCall: {id: "b", name: "run_command", args: {CommandLine: "nix build"}}, result: "Task: c/task-1\nStatus: RUNNING\nLog: file:///x\n\nCommand output:\nCommand exited with code 1.\n"}' | hook log-failure > /dev/null
            [ "$(wc -l < "$agyState/failures.jsonl")" -eq 4 ]

            # Edits by another session need no account; a failed edit credits nobody.
            agyStart 0 > /dev/null
            echo one > "$repo/agy-other.txt"
            other='{conversationId: "other", rootConversationId: "other"}'
            agyEdited() { agy "{hookEventName: \"PostToolUse\", error: \"$1\", toolCall: {id: \"e\", name: \"edit_file\", args: {Path: \"$repo/agy-other.txt\"}}, result: \"Edited.\"} + $other" | hook log-edit; }
            respond done
            agyEdited 'no match' > /dev/null
            agyStop 0 | jq -e '.decision == "continue" and (.reason | contains("    agy-other.txt"))' > /dev/null
            got=$(agyEdited "")
            [ -z "$got" ]
            got=$(agyStop 0)
            [ -z "$got" ]

            # Subagents log failures into the root session but start and end no rounds:
            # a subagent's first invocation does not replace the turn's snapshot.
            sub='{conversationId: "0f0f0f0f-0000-4000-8000-000000000000"}'
            agyStart 0 > /dev/null
            echo sub > "$repo/sub.txt"
            got=$(agy "{hookEventName: \"PreInvocation\", invocationNum: 0} + $sub" | hook round-start)
            [ -z "$got" ]
            agyRan 'make test' 2 'boom' "$sub" > /dev/null
            respond done
            got=$(agyStop 0 NO_TOOL_CALL "$sub")
            [ -z "$got" ]
            agyStop 0 | jq -e '.reason | contains("subagent run_command: make test -> boom") and contains("    sub.txt")' > /dev/null
            agyStop 1 > /dev/null

            # An unreadable transcript, or a malformed record in it, fails the hook
            # instead of passing for a reply that names nothing.
            agyStart 0 > /dev/null
            echo more >> "$repo/agy.txt"
            printf '%s\n' '{"type":"USER_INPUT","content":"go"}' '{"type":"PLANNER_RES' > "$transcript"
            if agyStop 0 2> /dev/null; then
              exit 1
            fi
            rm "$transcript"
            if agyStop 0 2> /dev/null; then
              exit 1
            fi
            if agy '{hookEventName: "Stop", executionNum: 0, terminationReason: "NO_TOOL_CALL", transcriptPath: null}' | hook round-end 2> /dev/null; then
              exit 1
            fi
            respond 'Edited agy.txt.'
            agyStop 0 > /dev/null

            # A hook error fails the hook with its message on stderr.
            if agy '{hookEventName: "Stop", conversationId: "../escape", rootConversationId: "../escape"}' | hook round-end 2> agy-err; then
              exit 1
            fi
            grep -q 'round-report round-end hook failed' agy-err

            # repo_path refuses paths that escape the repository root.
            python3 -c '
            import importlib.util, sys
            from pathlib import Path
            spec = importlib.util.spec_from_file_location("round_report", sys.argv[2])
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            top = Path(sys.argv[1])
            assert mod.repo_path(top, "a/b.txt") == top / "a/b.txt"
            assert mod.repo_path(top, "nested-bad/") == top / "nested-bad"
            assert mod.repo_path(Path("/"), "a/b.txt") == Path("/a/b.txt")
            for bad in ("../escape", f"../{top.name}-evil/x", "/etc/passwd", ".", "..", ""):
                try:
                    mod.repo_path(top, bad)
                except ValueError:
                    pass
                else:
                    raise AssertionError(f"accepted {bad!r}")
            for bad in (".", "..", ""):
                try:
                    mod.repo_path(Path("/"), bad)
                except ValueError:
                    pass
                else:
                    raise AssertionError(f"root accepted {bad!r}")
            ' "$repo" "$roundReport"
            touch "$out"
          '';
    };
}
