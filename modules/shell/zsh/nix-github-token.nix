{ metaOwner, ... }:
{
  # Authenticates Nix's GitHub fetches. An `access-tokens` setting would work too, but `nix config
  # show` prints its value, and through NIX_CONFIG every child process inherits it. Set system-wide,
  # because the daemon warns about a `netrc-file` that comes from a client.
  flake.nixosModules.base.nix.settings.netrc-file = "/run/user/${toString metaOwner.uid}/nix-netrc";

  flake.homeManagerModules.zsh =
    { lib, osConfig, ... }:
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
            # gh would hand back a token from the environment, which may belong to one project only.
            token=$(env -u GH_TOKEN -u GITHUB_TOKEN gh auth token --hostname github.com 2>/dev/null)
            if [[ -z $token ]]; then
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
