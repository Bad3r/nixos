{ metaOwner, ... }:
{
  # Authenticates Nix's GitHub fetches. An `access-tokens` setting would work too, but `nix config
  # show` prints its value, and through NIX_CONFIG every child process inherits it. Set system-wide,
  # because the daemon warns about a `netrc-file` that comes from a client.
  flake.nixosModules.base = {
    nix.settings.netrc-file = "/run/user/${toString metaOwner.uid}/nix-netrc";
    # The daemon reads the same nix.conf as root and lends the credentials to any account's
    # `builtin:fetchurl` build, which could copy a private repository into the store.
    systemd.services.nix-daemon.environment.NIX_CONFIG = "netrc-file = /etc/nix/netrc";
  };

  flake.homeManagerModules.zsh =
    {
      config,
      lib,
      osConfig,
      ...
    }:
    let
      ghConfigDir = "${config.xdg.configHome}/gh";
    in
    {
      # `gh auth token` costs about 40 ms, so only the first shell of a login session waits for it.
      # Later shells refresh the file in the background, which is how a rotated token arrives.
      programs.zsh.initContent = builtins.readFile ./_nix-github-token.zsh + ''
        _nix_netrc_start ${
          lib.escapeShellArgs [
            osConfig.nix.settings.netrc-file
            ghConfigDir
          ]
        }
        unfunction _nix_netrc_start
      '';
    };
}
