/*
  Scheduled cleanup of local branches whose upstream is gone on the remote or
  that were never pushed and are merged into the default branch, together with
  the worktrees backing them under the configured roots, and of worktrees with a
  detached HEAD that are missing or merged.
  Wraps scripts/prune-stale-worktrees.sh; the timer only ever runs the safe
  --apply mode, never --force. Deleted tips stay recoverable under
  refs/prune-backup/ for backupRetentionDays, except merged ones, whose commits
  are in the default branch.
*/
{
  flake.homeManagerModules.apps."worktree-prune" =
    {
      lib,
      pkgs,
      config,
      ...
    }:
    let
      cfg = config.programs.worktreePrune;

      worktreeRemoveSafe = pkgs.writeShellApplication {
        name = "git-worktree-remove-safe";
        runtimeInputs = with pkgs; [
          git
          coreutils
          diffutils
          gnused
        ];
        text = builtins.readFile ../../scripts/git-worktree-remove-safe.sh;
      };

      pruneScript = pkgs.writeShellApplication {
        name = "prune-stale-worktrees";
        runtimeInputs = with pkgs; [
          git
          coreutils
          findutils
          gnused
          util-linux
          jq
          worktreeRemoveSafe
        ];
        text = builtins.readFile ../../scripts/prune-stale-worktrees.sh;
      };

      applyArgs = [
        "--apply"
        "--backup-retention-days"
        (toString cfg.backupRetentionDays)
      ]
      ++ lib.optionals (cfg.mergedAfterDays != null) [
        "--merged-after-days"
        (toString cfg.mergedAfterDays)
      ]
      ++ lib.concatMap (root: [
        "--root"
        root
      ]) cfg.roots
      ++ lib.concatMap (repo: [
        "--repo"
        repo
      ]) cfg.repos;
    in
    {
      options.programs.worktreePrune = {
        enable = lib.mkEnableOption "scheduled pruning of stale local branches and worktrees";

        roots = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "${config.home.homeDirectory}/trees" ];
          description = "Worktree roots scanned for stale worktrees.";
        };

        repos = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "/home/user/nixos" ];
          description = ''
            Repositories scanned for gone branches even when they have no
            worktree under the roots. Missing paths are reported and skipped.
          '';
        };

        schedule = lib.mkOption {
          type = lib.types.str;
          default = "*-*-01,15 05:00:00";
          description = ''
            Systemd calendar expression for the cleanup timer. systemd has no
            "biweekly" shorthand; the default runs on the 1st and 15th of each
            month for an approximately two-week cadence.
          '';
        };

        mergedAfterDays = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.unsigned;
          default = 7;
          description = ''
            Days without activity after which a branch that has no remote branch
            of its own is pruned, if the default branch of origin has its
            commits or the same patches. Worktrees with a detached HEAD that the
            default branch contains are removed after as long. null keeps both.
          '';
        };

        backupRetentionDays = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 90;
          description = ''
            Days to keep refs/prune-backup/* refs of deleted branches. 0
            disables expiry (keep backups indefinitely), matching the CLI's
            --backup-retention-days 0.
          '';
        };
      };

      config = lib.mkIf cfg.enable {
        assertions = [
          {
            assertion = cfg.roots != [ ] || cfg.repos != [ ];
            message = "programs.worktreePrune needs at least one root or repo to scan.";
          }
        ];

        home.packages = [ pruneScript ];

        systemd.user = {
          services.worktree-prune = {
            Unit = {
              Description = "Prune stale local branches and worktrees";
              X-SwitchMethod = "keep-old";
            };
            Service = {
              Type = "oneshot";
              ExecStart = "${pruneScript}/bin/prune-stale-worktrees ${lib.escapeShellArgs applyArgs}";
              # A run without a terminal would otherwise wait on the SSH_ASKPASS dialog.
              Environment = [
                "GIT_TERMINAL_PROMPT=0"
                "GIT_ASKPASS="
                "SSH_ASKPASS_REQUIRE=never"
              ];
              # Exit 2 means candidates were skipped by a safety check, which
              # is expected on a schedule (dirty WIP trees stay in place).
              SuccessExitStatus = "2";
              TimeoutStartSec = "30m";
            };
          };

          timers.worktree-prune = {
            Unit.Description = "Prune stale local branches and worktrees timer";
            Timer = {
              OnCalendar = cfg.schedule;
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };
      };
    };
}
