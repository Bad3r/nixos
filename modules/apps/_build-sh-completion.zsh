#compdef build.sh

_build_sh_hosts() {
  local flake_dir=""
  # host included: zsh runs a completion function in the interactive
  # shell rather than a subshell, so the read loop below assigned into
  # whatever the operator had under that name.
  local i word host host_output
  local -a hosts
  local hosts_apply='hosts: builtins.concatStringsSep "\n" (builtins.filter (name: (builtins.getAttr name hosts).shareCommon or false) (builtins.attrNames hosts))'

  for (( i = 1; i <= CURRENT; i++ )); do
    word="${words[i]}"
    case "${word}" in
      (-p|--flake-dir)
        if (( i < CURRENT )); then
          flake_dir="${words[i+1]}"
        fi
        ;;
    esac
  done

  if [[ -z "${flake_dir}" ]]; then
    flake_dir="."
  fi
  # words holds the text as typed. Only the home directory is expanded: a full
  # expansion would run a command in the path.
  if [[ "${flake_dir}" == \~(|/*) ]]; then
    flake_dir="${HOME}${(Q)flake_dir#\~}"
  elif [[ "${flake_dir}" == (\"|)\$(HOME|\{HOME\})(|[/\"]*) ]]; then
    local quote="${(M)flake_dir#\"}"
    flake_dir="${quote}${flake_dir#(\"|)\$(HOME|\{HOME\})}"
    flake_dir="${HOME}${(Q)flake_dir}"
  else
    flake_dir="${(Q)flake_dir}"
  fi
  # Absolute before it reaches Nix, as build.sh resolves -p and
  # scripts/cache-coverage.sh resolves --flake-dir. Nix reads a
  # relative value with no slash as an indirect flakeref: `-p nixos`
  # becomes flake:nixos from the registries.
  flake_dir="${flake_dir:A}"

  host_output="$(
    nix eval --raw "${flake_dir}#lib.nixos.hosts" \
      --apply "${hosts_apply}" \
      2>/dev/null || true
  )"

  if [[ -n "${host_output}" ]]; then
    while IFS= read -r host; do
      [[ -n "${host}" ]] && hosts+=("${host}")
    done <<< "${host_output}"
  fi

  if (( ${#hosts[@]} == 0 )); then
    if command -v hostname >/dev/null 2>&1; then
      hosts+=("$(hostname)")
    fi
  fi

  if (( ${#hosts[@]} > 0 )); then
    _describe -t hosts "flake host" hosts
  fi
}

_build_sh() {
  _arguments -S \
    '(-p --flake-dir)'{-p,--flake-dir}'[set configuration directory]:directory:_files -/' \
    '(-t --host)'{-t,--host}'[specify target hostname]:hostname:_build_sh_hosts' \
    '(-o --offline)'{-o,--offline}'[build in offline mode]' \
    '(-v --verbose)'{-v,--verbose}'[enable verbose output]' \
    '--boot[install as next-boot generation]' \
    '--allow-dirty[allow running with a dirty git worktree]' \
    '--allow-secret-copy[build even when the secrets guard flags an untracked path]' \
    '--update[run flake metadata refresh and update before building]' \
    '--skip-hooks[skip pre-commit validation]' \
    '--skip-check[skip nix flake check validation]' \
    '--skip-all[skip all validation steps]' \
    '--skip-firmware[skip firmware refresh/check/apply after switch]' \
    '--keep-going[continue building despite failures]' \
    '--fallback[build from source if binary substitutes fail]' \
    '--bootstrap[use extra substituters for first build (root only)]' \
    '--cache-coverage[fail before deploy on unexpected local source builds]' \
    '(-h --help)'{-h,--help}'[show help message]'
}

_build_sh "$@"
