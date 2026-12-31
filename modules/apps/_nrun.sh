usage() {
  cat <<'EOF'
nrun - run a nixpkgs package with unfree packages allowed

Usage:
  nrun [--] <nixpkgs-attr> [args...]

Options:
  -h, --help  Show this help and exit.
  --          Stop option parsing.

Environment:
  NIXPKGS_ALLOW_UNFREE defaults to 1 when unset.
EOF
}

if [[ $# -eq 0 ]]; then
  usage >&2
  exit 2
fi

case "$1" in
  -h|--help)
    usage
    exit 0
    ;;
  --)
    shift
    if [[ $# -eq 0 ]]; then
      usage >&2
      exit 2
    fi
    ;;
  -*)
    echo "nrun: unknown option: $1" >&2
    usage >&2
    exit 2
    ;;
esac

pkg="$1"
shift

export NIXPKGS_ALLOW_UNFREE="${NIXPKGS_ALLOW_UNFREE:-1}"
exec nix run --impure "nixpkgs#$pkg" -- "$@"
