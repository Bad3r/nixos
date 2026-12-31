# shellcheck shell=bash
# _telemetry.nix sets the shell options, the environment and agy.
# shellcheck disable=SC2154
if [ "${1:-}" = "acp" ]; then
	shift
	for arg in "$@"; do
		[ "$arg" = "--" ] && break
		case "$arg" in
		-disable_telemetry=* | --disable_telemetry=* | -disable-telemetry=* | --disable-telemetry=*)
			val="${arg#*=}"
			case "$val" in
			1 | t | T | TRUE | true | True) ;;
			*)
				echo "agy: telemetry is disabled by NixOS configuration and cannot be re-enabled ($arg)" >&2
				exit 2
				;;
			esac
			;;
		esac
	done
	set -- acp --disable_telemetry "$@"
fi
exec -a "$0" "$agy" "$@"
