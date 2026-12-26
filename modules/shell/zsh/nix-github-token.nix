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
      programs.zsh.initContent = ''
        () {
          emulate -L zsh
          setopt no_monitor
          (( $+commands[gh] )) || return 0

          local netrc=${lib.escapeShellArg osConfig.nix.settings.netrc-file}
          # False in a root shell, whose file the owner could not read, and without a login session.
          [[ -O ''${netrc:h} ]] || return 0

          _nix_netrc_refresh() {
            umask 077
            local token host
            # A shell may carry a token or gh login that belongs to one project only.
            token=$(env -u GH_TOKEN -u GITHUB_TOKEN GH_CONFIG_DIR=${lib.escapeShellArg ghConfigDir} \
              gh auth token --hostname github.com 2>/dev/null)
            if [[ -z $token ]]; then
              # A locked keyring fails like a logout, but gh still lists the account.
              command grep -qs '^github\.com:' ${lib.escapeShellArg "${ghConfigDir}/hosts.yml"} ||
                command rm -f -- $1
              return 0
            fi
            for host in github.com api.github.com; do
              print -r -- "machine $host login x-access-token password $token"
            done >| $1.$$ && command mv -f -- $1.$$ $1
          }
          if [[ -s $netrc ]]; then
            ( _nix_netrc_refresh $netrc ) &!
          else
            ( _nix_netrc_refresh $netrc )
          fi
          unfunction _nix_netrc_refresh
        }
      '';
    };
}
