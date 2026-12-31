# shellcheck shell=bash
# spwn.nix sets systemd_bin. Nothing here changes PATH, because the command gets it.
# shellcheck disable=SC2154
set -euo pipefail

usage() {
	local text
	IFS= read -rd '' text <<'EOF' || true
spwn - launch a command as a transient per-user systemd unit

Usage:
  spwn [OPTIONS] COMMAND [ARGS...]
  spwnd COMMAND [ARGS...]

By default, spwn runs COMMAND in a foreground transient .scope.
Detached mode runs COMMAND as a transient .service and prints the
generated service unit name after systemd accepts the start request.
A detached command gets the PATH of the caller, but its other variables
come from the systemd user manager.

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
	printf '%s' "$text"
}

detached=false
verbose=false

while [[ $# -gt 0 ]]; do
	case "$1" in
	-d | --detached)
		detached=true
		shift
		;;
	-v | --verbose)
		verbose=true
		shift
		;;
	-h | --help)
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

command_name="${1%/}"
command_name="${command_name##*/}"
escaped_command="$("$systemd_bin/systemd-escape" -- "$command_name")"
uuid="$(</proc/sys/kernel/random/uuid)"
unit_base="spwn-${escaped_command}-${uuid}"

# systemd would otherwise expand ${name} and $$ in the arguments.
if $detached; then
	unit="${unit_base}.service"
	if ! run_output="$("$systemd_bin/systemd-run" --user --expand-environment=no --setenv=PATH --collect --same-dir --service-type=exec --unit "$unit_base" -- "$@" 2>&1)"; then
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

exec "$systemd_bin/systemd-run" --user --expand-environment=no --scope --unit "$unit_base" -- "$@"
