{
  lib,
  pkgs,
  profileDirectory,
  scratchDir,
  # The paths with a sandbox rule of their own.
  ruledPaths,
  sbx ? null,
}:
let
  sessionTmpdir = import ../_session-tmpdir.nix { inherit lib scratchDir; };
  execPolicyRule =
    {
      pattern,
      decision ? "allow",
      justification ? null,
    }:
    let
      justificationPart = lib.optionalString (
        justification != null
      ) ", justification=${builtins.toJSON justification}";
    in
    "prefix_rule(pattern=${builtins.toJSON pattern}, decision=${builtins.toJSON decision}${justificationPart})";

  execPolicyHostExecutable =
    {
      name,
      paths,
    }:
    "host_executable(name=${builtins.toJSON name}, paths=${builtins.toJSON paths})";

  # A write rule grants the target of a symlink at its path. These run outside the
  # sandbox, so they must not move such a folder away: a sandboxed command could
  # then put a symlink there. A folder with a read rule would become writable in
  # the trash.
  rmShim = import ../_rm-shim.nix {
    inherit lib pkgs;
    keep = ruledPaths;
  };

  # `rip` with rm's flags only. Its --unbury restores to any path that a record in
  # the trash names, and a sandboxed command can write such a record.
  ripShim = pkgs.writeShellScriptBin "rip" ''
    status=0
    ${rmShim}/bin/rm "$@" || status=$?
    if [ "$status" -eq 2 ]; then
      echo "rip: for its other options, run /run/current-system/sw/bin/rip and ask for approval" >&2
    fi
    exit "$status"
  '';

  shims = pkgs.symlinkJoin {
    name = "codex-trash-shims";
    paths = [
      rmShim
      ripShim
    ];
  };

  # Route bare `rm` through the trash-cli-backed shim (PATH prepend plus a top-level
  # rm() function) so `find -exec rm`, `xargs rm`, and nested shells inside a
  # Codex session trash deletions instead of running coreutils rm. Mirrors the
  # claude-code wrapper. The `rm` allow rule runs it outside bwrap, so the shim,
  # not the sandbox, is what keeps those deletions recoverable.
  #
  # Keep the wrapper executable named `bash` so Codex continues to classify
  # `bash -lc ...` invocations as shell commands and applies execpolicy to the
  # inner script instead of requiring a blanket allowlist for the wrapper.
  codexBashWrapper = pkgs.writeShellScriptBin "bash" ''
    set -euo pipefail

    direnvBin=${lib.getExe pkgs.direnv}
    realBash=${lib.getExe pkgs.bashInteractive}
    rmShimPath=${rmShim}/bin/rm

    # Only `rm` and `rip` live in this dir, so prepending shadows nothing else; on
    # PATH so both are shimmed for every shell invocation form, not just -c below.
    export PATH=${shims}/bin''${PATH:+:$PATH}

    ${sessionTmpdir "CODEX_SESSION_ID"}

    restoreCodexShellEnv() {
      if [ -n "''${CODEX_ORIGINAL_LD_PRELOAD-}" ]; then
        export LD_PRELOAD="$CODEX_ORIGINAL_LD_PRELOAD"
      else
        unset LD_PRELOAD
      fi
      unset CODEX_ORIGINAL_LD_PRELOAD NSS_WRAPPER_PASSWD NSS_WRAPPER_GROUP
    }

    if [ "$#" -ge 2 ] && { [ "$1" = "-c" ] || [ "$1" = "-lc" ]; }; then
      shellFlag="$1"
      wrappedCommand="$2"
      shift 2

      export CODEX_WRAPPED_COMMAND="$wrappedCommand"
      restoreCodexShellEnv
      exec "$realBash" "$shellFlag" '
        # Mirror interactive direnv behavior for Codex non-interactive shell commands.
        if direnvExports="$("'"$direnvBin"'" export bash 2>/dev/null)"; then
          eval "$direnvExports"
        fi
        # direnv (e.g. nix-direnv use-flake) can prepend dev-shell bins and
        # push the shim down PATH; re-prepend it so command rm, find -exec rm,
        # xargs rm, and nested shells resolve the shim, not coreutils rm.
        export PATH=${shims}/bin''${PATH:+:$PATH}
        rm() {
          "'"$rmShimPath"'" "$@"
        }
        eval "$CODEX_WRAPPED_COMMAND"
      ' "$@"
    fi

    restoreCodexShellEnv
    exec "$realBash" "$@"
  '';

  execPolicyManagedRules =
    let
      # An allow rule runs the command outside bwrap in every sandbox mode, so
      # only commands that can neither write files nor run other programs qualify.
      # Without a host_executable entry, a rule also matches any absolute path that
      # ends in the name, such as a script a sandboxed command wrote.
      readOnlyCommands = [
        "head"
        "tail"
        "nl"
        "strings"
        "readlink"
        "grep"
        "jq"
        "cat"
        "stat"
        "ls"
        "eza"
        "du"
        "lsblk"
      ];

      # Prompt outranks the `sbx` allow; sbx's own refusal reads env the agent controls.
      promptedSbxRules =
        map
          (pattern: {
            inherit pattern;
            decision = "prompt";
            justification = "Boots an internet image with egress; the owner runs it.";
          })
          [
            [
              "sbx"
              "base"
              "prepare"
            ]
            [
              "sbx"
              "--json"
              "base"
              "prepare"
            ]
          ];

      promptedGitRules = [
        {
          pattern = [
            "git"
            "clean"
          ];
          decision = "prompt";
          justification = "Potentially destructive git command; ask before running.";
        }
        {
          pattern = [
            "git"
            "reset"
          ];
          decision = "prompt";
          justification = "Potentially destructive git command; ask before running.";
        }
        {
          pattern = [
            "git"
            "rebase"
          ];
          decision = "prompt";
          justification = "History-rewriting git command; ask before running.";
        }
        {
          pattern = [
            "git"
            "restore"
          ];
          decision = "prompt";
          justification = "This can discard tracked changes; ask before running.";
        }
        {
          pattern = [
            "git"
            "stash"
            "drop"
          ];
          decision = "prompt";
          justification = "Dropping a stash is destructive; ask before running.";
        }
        {
          pattern = [
            "git"
            "stash"
            "clear"
          ];
          decision = "prompt";
          justification = "Clearing stashes is destructive; ask before running.";
        }
        {
          pattern = [
            "git"
            "stash"
            "pop"
          ];
          decision = "prompt";
          justification = "Popping a stash mutates the worktree; ask before running.";
        }
        {
          pattern = [
            "git"
            "branch"
            "-d"
          ];
          decision = "prompt";
          justification = "Branch deletion should ask before running.";
        }
        {
          pattern = [
            "git"
            "branch"
            "-D"
          ];
          decision = "prompt";
          justification = "Force branch deletion should ask before running.";
        }
        {
          pattern = [
            "git"
            "branch"
            "--delete"
          ];
          decision = "prompt";
          justification = "Branch deletion should ask before running.";
        }
        {
          pattern = [
            "git"
            "tag"
            "-d"
          ];
          decision = "prompt";
          justification = "Tag deletion should ask before running.";
        }
        {
          pattern = [
            "git"
            "tag"
            "--delete"
          ];
          decision = "prompt";
          justification = "Tag deletion should ask before running.";
        }
        {
          pattern = [
            "git"
            "worktree"
            "remove"
          ];
          decision = "prompt";
          justification = "Removing a worktree can delete files; ask before running.";
        }
        {
          pattern = [
            "git"
            "remote"
            "prune"
          ];
          decision = "prompt";
          justification = "Remote prune deletes remote-tracking refs; ask before running.";
        }
        {
          pattern = [
            "git"
            "filter-branch"
          ];
          decision = "prompt";
          justification = "History-rewriting git command; ask before running.";
        }
        {
          pattern = [
            "git"
            "filter-repo"
          ];
          decision = "prompt";
          justification = "History-rewriting git command; ask before running.";
        }
        {
          pattern = [
            "git"
            "gc"
          ];
          decision = "prompt";
          justification = "Garbage collection can make history harder to recover; ask before running.";
        }
        {
          pattern = [
            "git"
            "prune"
          ];
          decision = "prompt";
          justification = "Pruning unreachable objects should ask before running.";
        }
        {
          pattern = [
            "git"
            "reflog"
            "expire"
          ];
          decision = "prompt";
          justification = "Expiring reflog entries reduces recovery options; ask before running.";
        }
        {
          pattern = [
            "git"
            "push"
            "-f"
          ];
          decision = "prompt";
          justification = "Force push should ask before running.";
        }
        {
          pattern = [
            "git"
            "push"
            "--force"
          ];
          decision = "prompt";
          justification = "Force push should ask before running.";
        }
        {
          pattern = [
            "git"
            "push"
            "--force-with-lease"
          ];
          decision = "prompt";
          justification = "Force push should ask before running.";
        }
        {
          pattern = [
            "git"
            "push"
            "--mirror"
          ];
          decision = "prompt";
          justification = "Mirroring a push can rewrite or delete many remote refs; ask before running.";
        }
        {
          pattern = [
            "git"
            "push"
            "--delete"
          ];
          decision = "prompt";
          justification = "Deleting remote refs should ask before running.";
        }
        {
          pattern = [
            "git"
            "push"
            "--prune"
          ];
          decision = "prompt";
          justification = "Pruning remote refs should ask before running.";
        }
      ];

      forbiddenRmRules = [
        {
          pattern = [ "/bin/rm" ];
          decision = "forbidden";
          justification = "Use `rm` (shimmed to `rip`) or `rip` directly.";
        }
        {
          pattern = [ "/usr/bin/rm" ];
          decision = "forbidden";
          justification = "Use `rm` (shimmed to `rip`) or `rip` directly.";
        }
        {
          pattern = [ "/run/current-system/sw/bin/rm" ];
          decision = "forbidden";
          justification = "Use `rm` (shimmed to `rip`) or `rip` directly.";
        }
      ];
    in
    lib.concatStringsSep "\n" (
      [
        "# Managed by Home Manager. Edit modules/agents/codex/_exec-policy.nix."
        "# Allowed commands run outside the sandbox, even under --sandbox read-only."
        "# Nix commands run sandboxed: the workspace permissions profile grants ~/.cache/nix"
        "# write access and allows the Nix daemon Unix socket at /nix/var/nix/daemon-socket/socket."
        "# Git destructive coverage is best-effort: execpolicy only matches argv prefixes,"
        "# so forms like `git -C repo reset --hard`, `git checkout -- path`, or"
        "# `git push origin main --force` do not hit these prompt rules."
        ""
        "# Bare rm resolves to a local shim that runs trash-cli. Common absolute rm paths are forbidden."
        (execPolicyHostExecutable {
          name = "rm";
          paths = [ "${rmShim}/bin/rm" ];
        })
        (execPolicyRule {
          pattern = [ "rm" ];
          decision = "allow";
          justification = "Bare `rm` is rewritten to the local trash-cli-backed shim.";
        })
        (execPolicyHostExecutable {
          name = "rip";
          paths = [ "${ripShim}/bin/rip" ];
        })
        (execPolicyRule {
          pattern = [ "rip" ];
          justification = "Bare `rip` is rewritten to a local shim that takes rm's flags only.";
        })
        ""
        "# Read-only commands"
      ]
      ++ lib.concatMap (cmd: [
        (execPolicyHostExecutable {
          name = cmd;
          paths = [
            "/run/current-system/sw/bin/${cmd}"
            "${profileDirectory}/bin/${cmd}"
          ];
        })
        (execPolicyRule { pattern = [ cmd ]; })
      ]) readOnlyCommands
      ++ [
        ""
        "# Destructive git prefixes that must ask first"
      ]
      ++ map execPolicyRule promptedGitRules
      ++ [
        ""
        "# Common rm bypass paths are forbidden"
      ]
      ++ map execPolicyRule forbiddenRmRules
      ++ lib.optionals (sbx != null) [
        ""
        "# An allow rule also runs sbx outside bwrap; it writes ~/.local/share/sbx and starts user units."
        (execPolicyHostExecutable {
          name = "sbx";
          paths = [
            "/run/current-system/sw/bin/sbx"
            (lib.getExe sbx)
          ];
        })
        (execPolicyRule { pattern = [ "sbx" ]; })
      ]
      ++ lib.optionals (sbx != null) (map execPolicyRule promptedSbxRules)
    )
    + "\n";

  execPolicyManagedRulesFile = pkgs.writeText "codex-managed.rules" execPolicyManagedRules;
in
{
  inherit
    codexBashWrapper
    execPolicyManagedRulesFile
    rmShim
    shims
    ;
}
