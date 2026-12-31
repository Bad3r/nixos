# shellcheck shell=bash
# _shell.nix sets the shell options, restores the environment from before the
# proxy, sets TMPDIR, and then direnvBin, realBash, rmShimDir, rmShimPath,
# atuinSetup and atuinEnd.
# shellcheck disable=SC2016,SC2154
selfPath="${BASH_SOURCE[0]}"
case "$selfPath" in
*/*)
	selfDir="${selfPath%/*}"
	selfDir="${selfDir:-/}"
	;;
*) selfDir="." ;;
esac
selfBin="$(cd -- "$selfDir" && pwd -P)"
unset selfPath selfDir

newPath=""
if [ -n "${PATH:-}" ]; then
	IFS=: read -ra pathParts <<<"$PATH"
	for dir in "${pathParts[@]}"; do
		[ -n "$dir" ] || continue
		[ "${dir%/}" = "$selfBin" ] && continue
		newPath="${newPath:+$newPath:}$dir"
	done
fi
export PATH=$rmShimDir${newPath:+:$newPath}

# Restricted terminal sandboxes may not mount the scratch directory writable; fall back to /tmp.
if [ -z "${TMPDIR:-}" ] || [ ! -d "$TMPDIR" ] || [ ! -w "$TMPDIR" ]; then
	export TMPDIR=/tmp
fi

originalArgs=("$@")
options=()
haveCommand=0
while [ "$#" -gt 0 ]; do
	case "$1" in
	-- | -)
		options+=("$1")
		shift
		break
		;;
	-rcfile | --rcfile | -init-file | --init-file | -o | +o | -O | +O)
		options+=("$1")
		shift
		if [ "$#" -gt 0 ]; then
			options+=("$1")
			shift
		fi
		;;
	--*)
		options+=("$1")
		shift
		;;
	-norc | -noprofile | -posix | -restricted | -verbose | -login | -noediting | -nobraceexpansion | -nolineediting | -dump-strings | -dump-po-strings | -wordexp | -debugger | -help | -version | -rpm-requires)
		options+=("$1")
		shift
		;;
	-*)
		case "$1" in
		*c*) haveCommand=1 ;;
		esac
		# Each o or O takes one of the arguments that follow, as in `-euo pipefail`.
		optionNames="${1//[!oO]/}"
		options+=("$1")
		shift
		while [ -n "$optionNames" ] && [ "$#" -gt 0 ]; do
			options+=("$1")
			shift
			optionNames="${optionNames#?}"
		done
		;;
	+*)
		options+=("$1")
		shift
		;;
	*)
		break
		;;
	esac
done

if [ "$haveCommand" -eq 1 ] && [ "$#" -ge 1 ]; then
	export ANTIGRAVITY_WRAPPED_COMMAND="$1"
	shift

	exec "$realBash" "${options[@]}" '
    _agyCmd="${ANTIGRAVITY_WRAPPED_COMMAND:-}"
    unset ANTIGRAVITY_WRAPPED_COMMAND
    if direnvExports="$("'"$direnvBin"'" export bash 2>/dev/null || true)"; then
      eval "$direnvExports"
    fi
    export PATH='"$rmShimDir"'${PATH:+:$PATH}
    rm() {
      "'"$rmShimPath"'" "$@"
    }
    '"$atuinSetup"'
    eval -- "$_agyCmd"'"$atuinEnd"'
  ' "$@"
fi

exec "$realBash" "${originalArgs[@]}"
