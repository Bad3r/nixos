/*
  Launch wrapper for Claude Code: launch-time env, target-binary selection, and
  routing the shell tool through a controlled bash.

  Unlike codex (which overrides the passwd shell via nss_wrapper), Claude Code
  takes its shell from CLAUDE_CODE_SHELL, so the wrapper sets that variable.
*/
{
  lib,
  pkgs,
  claudePkg,
  bunInstallDir,
  externalBinary,
  installMethods,
  scratchDir,
  launcherDir,
  # Variables that route Claude Code through its local filter; empty when the filter is off.
  filterEnv ? { },
  filterUnit ? null,
}:
let
  rmShim = import ../_rm-shim.nix { inherit lib pkgs; };
  sessionTmpdir = import ../_session-tmpdir.nix { inherit lib scratchDir; };

  # _env.nix vars rendered as shell exports.
  claudeEnv = import ./_env.nix;
  envExports = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      name: value:
      let
        assignment = "export ${name}=${lib.escapeShellArg value}";
      in
      if lib.elem name claudeEnv.callerOverridable then
        ''if [ -z "''${${name}+x}" ]; then ${assignment}; fi''
      else
        assignment
    ) claudeEnv.vars
  );

  # Programs Claude Code starts do not trust the filter's certificate, so they get the caller's own
  # values back.
  callerName = name: "CLAUDE_WRAPPER_CALLER_${name}";
  # A value that is already the filter's comes from an outer session, which saved the caller's.
  saveCallerEnv = lib.concatLines (
    lib.mapAttrsToList (name: value: ''
      if [ -z "''${${name}+x}" ]; then
        unset ${callerName name}
      elif [ "''${${name}}" != ${lib.escapeShellArg value} ]; then
        export ${callerName name}="''${${name}}"
      fi
    '') filterEnv
  );
  restoreCallerEnv = lib.concatLines (
    lib.mapAttrsToList (name: value: ''
      if [ "''${${name}-}" = ${lib.escapeShellArg value} ]; then
        if [ -n "''${${callerName name}+x}" ]; then
          export ${name}="''${${callerName name}}"
        else
          unset ${name}
        fi
      fi
    '') filterEnv
  );
  unfiltered = pkgs.writeShellScript "claude-code-unfiltered" ''
    ${restoreCallerEnv}
    exec "$@"
  '';

  # Claude runs its shell tool through this via CLAUDE_CODE_SHELL, which requires
  # the path to contain "bash" or "zsh", hence the `bash` name.
  claudeBashWrapper = pkgs.writeShellScriptBin "bash" ''
    set -euo pipefail

    direnvBin=${lib.getExe pkgs.direnv}
    realBash=${lib.getExe pkgs.bashInteractive}
    rmShimPath=${rmShim}/bin/rm

    # Only `rm` lives in this dir, so prepending shadows nothing else; on PATH so
    # bare `rm` is shimmed for every shell invocation form, not just -c below.
    export PATH=${rmShim}/bin''${PATH:+:$PATH}

    ${restoreCallerEnv}
    ${sessionTmpdir "CLAUDE_CODE_SESSION_ID"}
    # settings.json names the harness temp dir even while its volume is not mounted.
    if [ ! -d "''${TMPDIR:-/tmp}" ] || [ ! -w "''${TMPDIR:-/tmp}" ]; then
      export TMPDIR=/tmp
    fi

    # Claude Code runs its shell tool as `bash [OPTS] <command> [ARG...]`. OPTS is
    # any order/mix of short flags (-c, -l, -i, or bundles like -lc) and long
    # flags; newer Claude Code passes login as a separate flag, e.g.
    # `-c -l <command>`, so the command is not always $2. Scan past every option
    # word to find the first operand. A short flag bundle containing `c` selects
    # command mode; long flags (--login, --norc) never do, even when they contain
    # a "c". Non-command invocations (interactive/login shell, no `-c`) are exec'd
    # through untouched.
    originalArgs=("$@")
    options=()
    haveCommand=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --)
          options+=("$1")
          shift
          break
          ;;
        --*)
          options+=("$1")
          shift
          ;;
        -*c*)
          haveCommand=1
          options+=("$1")
          shift
          ;;
        -?*)
          options+=("$1")
          shift
          ;;
        *)
          break
          ;;
      esac
    done

    if [ "$haveCommand" -eq 1 ] && [ "$#" -ge 1 ]; then
      export CLAUDE_WRAPPED_COMMAND="$1"
      shift

      exec "$realBash" "''${options[@]}" '
        # Load direnv as an interactive shell would.
        if direnvExports="$("'"$direnvBin"'" export bash 2>/dev/null)"; then
          eval "$direnvExports"
        fi
        # direnv (e.g. nix-direnv use-flake) can prepend dev-shell bins and
        # push the shim down PATH; re-prepend it so command rm, find -exec rm,
        # xargs rm, and nested shells resolve the shim, not coreutils rm.
        export PATH=${rmShim}/bin''${PATH:+:$PATH}
        rm() {
          "'"$rmShimPath"'" "$@"
        }
        eval "$CLAUDE_WRAPPED_COMMAND"
      ' "$@"
    fi

    exec "$realBash" "''${originalArgs[@]}"
  '';

  # Also written to settings.json `env`, which reaches sessions that skip this
  # launcher, such as the desktop app's, which run its own Claude binary. Claude
  # restores its own PATH in the shell, and there that PATH lacks the rm shim: a
  # plain `rm` still goes to the trash, but `command rm` and `xargs rm` do not.
  sessionEnv = {
    # Claude's own temp; its shell tool narrows TMPDIR per session.
    TMPDIR = import ../_harness-tmp.nix scratchDir;
    CLAUDE_CODE_SHELL = "${claudeBashWrapper}/bin/bash";
  }
  // filterEnv;

  target =
    if installMethods.bun.enable then
      "${bunInstallDir}/bin/claude"
    else if installMethods.nix.enable then
      "${claudePkg}/bin/claude"
    else
      externalBinary;

  # Keep this assignment standalone. packages/tweakcc/shell-wrapper.patch
  # parses it to reach the wrapped Claude executable.
  targetScript = ''
    target=${lib.escapeShellArg target}
  '';

  wrapperBody = ''
    set -euo pipefail

    ${envExports}

    # Leading launcher-only flags for per-session observer control. Stop
    # at the first non-matching argument so `--` and Claude Code option values
    # pass through untouched.
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --observer)
          export CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=1
          shift
          ;;
        --no-observer)
          export CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=0
          shift
          ;;
        *)
          break
          ;;
      esac
    done

    export TMPDIR=${lib.escapeShellArg sessionEnv.TMPDIR}
    mkdir -p "$TMPDIR"

    # Covers Claude itself and any fallback shell (if CLAUDE_CODE_SHELL is
    # rejected); the controlled bash re-asserts the same prepend.
    export PATH=${rmShim}/bin''${PATH:+:$PATH}

    export CLAUDE_CODE_SHELL=${lib.escapeShellArg sessionEnv.CLAUDE_CODE_SHELL}

    ${saveCallerEnv}
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (name: value: "export ${name}=${lib.escapeShellArg value}") filterEnv
    )}
    ${lib.optionalString (filterUnit != null) ''
      # No direct fallback: requests fail while the filter is down.
      if ! ${pkgs.systemd}/bin/systemctl --user start ${filterUnit}.service; then
        echo "claude-wrapper: WARNING: the local filter did not start (systemctl --user status ${filterUnit})" >&2
      fi
    ''}

    # tmux and iTerm2 teammates start through this launcher instead of the bare
    # binary, which would skip everything above. A manual override is kept.
    if [ -z "''${CLAUDE_CODE_TEAMMATE_COMMAND-}" ]; then
      export CLAUDE_CODE_TEAMMATE_COMMAND=${lib.escapeShellArg "${launcherDir}/claude"}
    fi

    ${targetScript}

    if [ ! -x "$target" ]; then
      echo "claude-wrapper: ERROR: Claude Code binary not found or not executable at $target" >&2
      exit 127
    fi

    exec "$target" "$@"
  '';

  claudeWrapped = pkgs.writeShellScriptBin "claude" wrapperBody;
in
{
  inherit
    claudeWrapped
    sessionEnv
    unfiltered
    wrapperBody
    target
    ;
}
