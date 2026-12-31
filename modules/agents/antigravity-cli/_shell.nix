# Controlled bash wrapper and rm -> trash shim for Antigravity CLI and Hub.
# Antigravity runs `run_command` via `bash` from PATH, so prepending this dir
# intercepts tool shells while stripping itself before eval avoids recursion.
{
  lib,
  pkgs,
  scratchDir,
  # atuin package that records each run_command in history; null records nothing.
  atuin,
}:
let
  rmShim = import ../_rm-shim.nix { inherit lib pkgs; };
  sessionTmpdir = import ../_session-tmpdir.nix { inherit lib scratchDir; };
  proxy = import ./_proxy.nix;
  googleDeveloperKnowledge = import ./_google-developer-knowledge.nix;

  # Each fragment stays on the line it extends and hides its own xtrace, so the command keeps the
  # line numbers, stderr, status, $$ and signals it has without atuin; no atuin failure changes them.
  # The EXIT trap closes the row, and the call after eval covers a command that replaced the trap.
  # A command that ends in exec, or replaces the trap and exits early, leaves its row open; one
  # killed by a signal records the status of its last finished command. A command that defines
  # a builtin or _agyAtuinEnd function can change what the recorder runs.
  atuinSetup =
    lib.optionalString (atuin != null)
      ''{ _atuinId="$(${lib.getExe atuin} history start --author antigravity --author-kind agent -- "$_agyCmd" 2>/dev/null)" || _atuinId=""; _agyAtuinEnd() { _agyStatus=$1; builtin [ -n "''${_atuinId:-}" ] || builtin return 0; ${lib.getExe atuin} history end --exit "$1" "$_atuinId" >/dev/null 2>&1 || builtin :; _atuinId=""; }; trap "{ _agyAtuinEnd \"\$?\"; } 2>/dev/null" EXIT; } 2>/dev/null'';
  atuinEnd = lib.optionalString (
    atuin != null
  ) ''; { _agyAtuinEnd "$?"; builtin exit "$_agyStatus"; } 2>/dev/null'';

  antigravityBashWrapper = pkgs.writeShellScriptBin "bash" (
    ''
      set -euo pipefail

      ${proxy.restoreShellEnvSnippet lib}
      ${googleDeveloperKnowledge.shellUnsetSnippet}
      ${sessionTmpdir "ANTIGRAVITY_CONVERSATION_ID"}
      direnvBin=${lib.getExe pkgs.direnv}
      realBash=${lib.getExe pkgs.bashInteractive}
      rmShimDir=${rmShim}/bin
      rmShimPath=${rmShim}/bin/rm
      atuinSetup=${lib.escapeShellArg atuinSetup}
      atuinEnd=${lib.escapeShellArg atuinEnd}

    ''
    + builtins.readFile ./_bash-wrapper.sh
  );
in
{
  inherit
    antigravityBashWrapper
    rmShim
    ;
}
