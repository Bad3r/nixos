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
}:
let
  rmShim = import ../_rm-shim.nix { inherit lib pkgs; };
  sessionTmpdir = import ../_session-tmpdir.nix { inherit lib scratchDir; };

  # _env.nix vars minus ccOnly, rendered as shell exports.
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
    ) (builtins.removeAttrs claudeEnv.vars claudeEnv.ccOnly)
  );
  # Remote Control is gated on vB() in the 2.1.247 binary, which is false when
  # DISABLE_GROWTHBOOK is set or when x() leaves "default"; x() reads the ccOnly
  # names and DO_NOT_TRACK. Plain claude clears them all, so a session variable
  # or an enclosing cc session cannot turn the opt-out back on.
  telemetryOnBlock = ''
    unset ${lib.concatStringsSep " " claudeEnv.ccOnly} DO_NOT_TRACK
    unset DISABLE_GROWTHBOOK CLAUDE_CODE_DISABLE_FEATURE_FLAGS
  '';
  telemetryOffBlock = lib.concatMapStringsSep "\n" (
    name: "export ${name}=${lib.escapeShellArg claudeEnv.vars.${name}}"
  ) claudeEnv.ccOnly;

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

    ${sessionTmpdir "CLAUDE_CODE_SESSION_ID"}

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

  # `name` and `sibling` are the two launcher names in launcherDir.
  mkWrapperBody =
    {
      name,
      sibling,
      telemetryBlock,
    }:
    ''
      set -euo pipefail

      ${telemetryBlock}
      ${envExports}

      # Leading launcher-only flags for per-session observer control (shared by
      # claude and cc). Stop at the first non-matching argument so `--`
      # and Claude Code option values pass through untouched.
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

      # Scratch root for Claude's own temp; its shell tool narrows TMPDIR per session.
      tmpDir=${lib.escapeShellArg scratchDir}
      mkdir -p "$tmpDir"
      export TMPDIR="$tmpDir"

      # Covers Claude itself and any fallback shell (if CLAUDE_CODE_SHELL is
      # rejected); the controlled bash re-asserts the same prepend.
      export PATH=${rmShim}/bin''${PATH:+:$PATH}

      export CLAUDE_CODE_SHELL=${lib.escapeShellArg "${claudeBashWrapper}/bin/bash"}

      # tmux and iTerm2 teammates start through this launcher instead of the bare
      # binary, which would skip everything above. Replace unset, empty, or the
      # sibling launcher's path so nested sessions do not cross-wire teammates,
      # while keeping any manual override intact.
      case "''${CLAUDE_CODE_TEAMMATE_COMMAND-}" in
        "" | ${lib.escapeShellArg "${launcherDir}/${sibling}"})
          export CLAUDE_CODE_TEAMMATE_COMMAND=${lib.escapeShellArg "${launcherDir}/${name}"}
          ;;
      esac

      ${targetScript}

      if [ ! -x "$target" ]; then
        echo "claude-wrapper: ERROR: Claude Code binary not found or not executable at $target" >&2
        exit 127
      fi

      exec "$target" "$@"
    '';

  # Default launcher: telemetry and nonessential traffic stay on, which Remote
  # Control needs.
  wrapperBody = mkWrapperBody {
    name = "claude";
    sibling = "cc";
    telemetryBlock = telemetryOnBlock;
  };
  claudeWrapped = pkgs.writeShellScriptBin "claude" wrapperBody;

  # Same launcher with the ccOnly opt-outs set, so Remote Control is unavailable.
  # The name shadows the usual C compiler alias; modules/apps/gcc drops that
  # alias and points build tools at gcc.
  ccWrapped = pkgs.writeShellScriptBin "cc" (mkWrapperBody {
    name = "cc";
    sibling = "claude";
    telemetryBlock = telemetryOffBlock;
  });
in
{
  inherit
    claudeWrapped
    ccWrapped
    wrapperBody
    target
    ;
}
