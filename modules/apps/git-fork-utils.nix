/*
  Package: git-fork-utils
  Description: Git fork maintenance utilities.
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Provides `git-fork-sync`, also invocable as `git fork-sync`, for pulling fork branches from origin and optional upstream.
    * Provides `git-fork-reset`, also invocable as `git fork-reset`, for refreshing fork branches from upstream.
    * Backs up dirty, untracked, and ignored local state with `git stash --all` before resetting.

  Options:
    --no-push: Reset locally without force-with-lease pushing to origin.
    -c <path>: Run against a local repository path instead of the current directory.
    --yes: Confirm the destructive reset without an interactive prompt.
    --dry-run: Print the Git operations that would run without changing the repository.
    --upstream <repo>: Add the upstream remote when missing, accepting owner/repo, GitHub URLs, or fully qualified Git remotes.
    --upstream-remote <name>: Use a remote name other than upstream.
    --origin-remote <name>: Use a push remote name other than origin.
    -h, --help: Print usage information.

  Notes:
    * In `git fork-*` form, `--help` opens a manpage; use `-h`.
    * Backup stashes are never dropped automatically.
*/
_:
let
  GitForkUtilsModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."git-fork-utils".extended;

      gitForkSyncWrapper = pkgs.writeShellApplication {
        name = "git-fork-sync";
        runtimeInputs = [
          cfg.package
          pkgs.coreutils
        ];
        text = builtins.readFile ./_git-fork-sync.sh;
      };

      gitForkResetWrapper = pkgs.writeShellApplication {
        name = "git-fork-reset";
        runtimeInputs = [
          cfg.package
          pkgs.coreutils
        ];
        text = builtins.readFile ./_git-fork-reset.sh;
      };
    in
    {
      options.programs."git-fork-utils".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable the git fork utility helpers.";
        };

        package = lib.mkPackageOption pkgs "git" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [
          gitForkSyncWrapper
          gitForkResetWrapper
        ];
      };
    };
in
{
  flake.nixosModules.apps."git-fork-utils" = GitForkUtilsModule;
}
