{ metaOwner, ... }:
let
  # A listed path that is not a repository fails every timer run.
  # The timers also clear the lock a killed run leaves in a listed
  # repository. Until then git skips the maintenance it starts on its own.
  repositories = [
    "/home/${metaOwner.username}/nixos"
    "/data/projects/igit/fork-nixpkgs"
    "/data/projects/igit/llm-agents.nix-fork"
  ];
in
{
  configurations.nixos.songbird.module = {
    home-manager.users.${metaOwner.username}.programs.git = {
      maintenance = {
        enable = true;
        inherit repositories;
      };
      # Commits left by deleted worktrees, rebases and dropped stashes are often
      # the only copy. By default a repack drops them after two weeks, and
      # pruning a missing worktree deletes its submodule repositories.
      includes = map (repository: {
        condition = "gitdir:${repository}/";
        contents.gc = {
          pruneExpire = "never";
          worktreePruneExpire = "never";
        };
      }) repositories;
    };
  };
}
