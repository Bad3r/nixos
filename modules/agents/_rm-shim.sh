# shellcheck shell=bash
# _rm-shim.nix sets the shell options, rip, realpath and the array keep.
# shellcheck disable=SC2154

force=0
verbose=0
one_file_system=0
operands=()

unsupported() {
	echo "rm shim: unsupported rm option '$1'; supported: -f, -r, -R, -d, -v, --force, --recursive, --dir, --verbose, --one-file-system" >&2
	exit 2
}

while [ "$#" -gt 0 ]; do
	case "$1" in
	--)
		shift
		operands+=("$@")
		break
		;;
	-f | --force) force=1 ;;
	-r | -R | --recursive | -d | --dir) ;;
	-v | --verbose) verbose=1 ;;
	--one-file-system) one_file_system=1 ;;
	--*) unsupported "$1" ;;
	-?*)
		bundle="${1#-}"
		if [ -n "${bundle//[dfRrv]/}" ]; then
			unsupported "$1"
		fi
		case "$bundle" in
		*f*) force=1 ;;
		esac
		case "$bundle" in
		*v*) verbose=1 ;;
		esac
		;;
	*) operands+=("$1") ;;
	esac
	shift
done

if [ "${#operands[@]}" -eq 0 ]; then
	if [ "$force" -eq 1 ]; then
		exit 0
	fi
	echo "rm: missing operand" >&2
	exit 1
fi

if [ "${#keep[@]}" -gt 0 ]; then
	for operand in "${operands[@]}"; do
		if [ -z "$operand" ]; then continue; fi
		# trash-put resolves .. in the text of the path, not through a link before it.
		IFS= read -rd "" path < <("$realpath" -msz -- "$operand") || exit 1
		if [ -L "$path" ]; then continue; fi
		for folder in "${keep[@]}"; do
			while [ "$folder" != "" ]; do
				if [ "$path" -ef "$folder" ]; then
					echo "rm shim: refusing to move '$operand': the sandbox has a rule for it or for a path in it" >&2
					exit 1
				fi
				folder="${folder%/*}"
			done
		done
	done
fi

flags=()
if [ "$force" -eq 1 ]; then
	flags+=(-f)
fi
if [ "$verbose" -eq 1 ]; then
	flags+=(-v)
fi
if [ "$one_file_system" -eq 1 ]; then
	flags+=(--one-file-system)
fi
exec "$rip" "${flags[@]}" -- "${operands[@]}"
