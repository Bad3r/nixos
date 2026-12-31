# Write gh's token to a netrc file for Nix: _nix_netrc_start NETRC GH_CONFIG_DIR.
_nix_netrc_start() {
  emulate -L zsh
  setopt no_monitor
  (( $+commands[gh] )) || return 0

  local netrc=$1 gh_config_dir=$2
  # False in a root shell, whose file the owner could not read, and without a login session.
  [[ -O ${netrc:h} ]] || return 0

  _nix_netrc_refresh() {
    umask 077
    local token host
    # A shell may carry a token or gh login that belongs to one project only.
    token=$(env -u GH_TOKEN -u GITHUB_TOKEN GH_CONFIG_DIR=$gh_config_dir \
      gh auth token --hostname github.com 2>/dev/null)
    if [[ -z $token ]]; then
      # A locked keyring fails like a logout, but gh still lists the account.
      command grep -qs '^github\.com:' $gh_config_dir/hosts.yml ||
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
