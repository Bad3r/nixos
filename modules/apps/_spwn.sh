set -euo pipefail

usage() {
  cat <<'EOF'
spwn - launch a command as a transient per-user systemd unit

Usage:
  spwn [OPTIONS] COMMAND [ARGS...]
  spwnd COMMAND [ARGS...]

By default, spwn runs COMMAND in a foreground transient .scope.
Detached mode runs COMMAND as a transient .service and prints the
generated service unit name after systemd accepts the start request.

Options:
  -d, --detached       Create a detached transient service.
  -v, --verbose        Print human context for the generated unit.
  -h, --help           Print this help and exit.
  --                   Stop option parsing.

Examples:
  spwn make test
  spwn -d long-task --flag
  spwn -d -v long-task --flag
  spwnd long-task --flag
EOF
}

detached=false
verbose=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--detached)
      detached=true
      shift
      ;;
    -v|--verbose)
      verbose=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "spwn: unknown option: $1" >&2
      exit 1
      ;;
    *)
      break
      ;;
  esac
done

if [[ $# -eq 0 ]]; then
  usage >&2
  exit 1
fi

command_name="$(basename -- "$1")"
escaped_command="$(systemd-escape -- "$command_name")"
uuid="$(uuidgen)"
unit_base="spwn-${escaped_command}-${uuid}"

# systemd would otherwise expand ${name} and $$ in the arguments.
if $detached; then
  unit="${unit_base}.service"
  if ! run_output="$(systemd-run --user --expand-environment=no --collect --same-dir --service-type=exec --unit "$unit_base" -- "$@" 2>&1)"; then
    if [[ -n "$run_output" ]]; then
      printf '%s\n' "$run_output" >&2
    fi
    exit 1
  fi

  printf '%s\n' "$unit"
  if $verbose; then
    printf 'systemctl --user status "%s"\n' "$unit" >&2
    printf 'journalctl --user-unit "%s"\n' "$unit" >&2
  fi
  exit 0
fi

unit="${unit_base}.scope"
if $verbose; then
  printf 'spwn: %s\n' "$unit" >&2
fi

exec systemd-run --user --expand-environment=no --scope --unit "$unit_base" -- "$@"
