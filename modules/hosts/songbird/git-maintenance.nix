{ metaOwner, ... }:
{
  configurations.nixos.songbird.module = {
    home-manager.users.${metaOwner.username}.programs.git.maintenance = {
      enable = true;
      # A listed path that is not a repository fails every timer run.
      # The timers also clear the lock a killed run leaves in a listed
      # repository. Until then git skips the maintenance it starts on its own.
      repositories = [
        "/home/${metaOwner.username}/nixos"
        "/data/projects/igit/fork-nixpkgs"
        "/data/projects/igit/llm-agents.nix-fork"
      ];
    };
  };
}
