{ metaOwner, ... }:
{
  configurations.nixos.songbird.module = {
    home-manager.users.${metaOwner.username}.services.spannercgIndex = {
      enable = true;
      repositories.nixos = {
        path = "/home/${metaOwner.username}/nixos";
        scipPython = true;
        requireExcludeSecrets = true;
        watchGitHead = true;
      };
    };
  };
}
