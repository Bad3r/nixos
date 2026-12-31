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
      checks."agents/hooks/round-report" = pkgs.runCommandLocal "agent-hook-round-report-check" {
        passthru.runtimeCheck = true;
        roundReport = ./round-report.py;
        repoPathTest = ../../../tests/round-report/test_repo_path.py;
        nativeBuildInputs = [
          pkgs.git
          pkgs.jq
          pkgs.python3
        ];
      } (builtins.readFile ../../../tests/round-report/run.sh);
    };
}
