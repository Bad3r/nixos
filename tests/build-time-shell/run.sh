# shellcheck shell=bash
# modules/meta/build-time-shell.nix sets sources, the scanned part of the tree.
# shellcheck disable=SC2016,SC2154
set -o errexit -o nounset -o pipefail

# The optional ! keeps the anchoring at a command position while
# admitting the negated spelling of it, which fails open the same
# way and is the more natural way to write an assertion that wants
# to report a leftover. A backtick after a space counts only in a for
# loop, because comments quote the name that way. The pattern covers the
# spellings planted below, not every one that Bash accepts.
scan() {
	local status=0 found
	found=$(grep -rnE \
		'^[[:space:]]*!?[[:space:]]*compgen\b|["=(|;&]`!?[[:space:]]*compgen\b|\bfor[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]+in[[:space:]]+`compgen\b|[;&|{()][[:space:]]*!?[[:space:]]*compgen\b|(^|[[:space:];&|({])[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+compgen\b|\b(if|elif|while|until|then|else|do)[[:space:]]+!?[[:space:]]*compgen\b' \
		"$@") || status=$?
	# 1 is "matched nothing"; 2 and up mean grep could not read a path
	# it was given, and an empty result from that is indistinguishable
	# from a clean tree. Reachable without anything being broken:
	# lib.fileset.toSource materializes a directory only when a file
	# in it matches, so $sources/tests exists only while tests/ still
	# holds a .sh file. Returned rather than reported, so the callers
	# abort: both assignments from scan fail under errexit.
	[ "$status" -le 1 ] || return "$status"
	# A comment line can name compgen after a parenthesis.
	sed -E '/^[^:]*:[0-9]+:[[:space:]]*#/d; /^$/d' <<<"$found"
}

planted="$PWD/planted"
mkdir -p "$planted"
# Assembled rather than written out, so this file is not a hit in its
# own scan and does not have to exclude itself from it. Each
# spelling that the pattern covers, including process-substitution
# openings and backtick substitutions, is planted and checked by
# name: a fixture for one of them proves only the alternative it
# happens to take.
printf 'if %s -A function; then :; fi\n' compgen >"$planted/plain.sh"
printf 'if ! %s -A function; then :; fi\n' compgen >"$planted/negated.sh"
printf 'elif %s -A function; then :; fi\n' compgen >"$planted/elif.sh"
printf 'true | %s -A function\n' compgen >"$planted/pipe.sh"
printf 'case x in *) %s -A function ;; esac\n' compgen >"$planted/case.sh"
printf 'if { %s -A function; }; then :; fi\n' compgen >"$planted/group.sh"
printf '( %s -A function )\n' compgen >"$planted/subshell.sh"
printf 'true |%s -A function\n' compgen >"$planted/pipe-tight.sh"
printf 'true &&%s -A function\n' compgen >"$planted/and-tight.sh"
printf 'true & %s -A function\n' compgen >"$planted/background.sh"
printf 'case x in *)%s -A function ;; esac\n' compgen >"$planted/case-tight.sh"
printf '# prose may name it (%s -A function)\n' compgen >"$planted/comment.sh"
printf 'if (%s -A function); then :; fi\n' compgen >"$planted/subshell-tight.sh"
printf 'while read -r _; do :; done < <(%s -A function)\n' compgen >"$planted/procsub.sh"
printf 'x=`%s -A function`\n' compgen >"$planted/backtick.sh"
printf 'if [ -n "`%s -A function`" ]; then :; fi\n' compgen >"$planted/backtick-quoted.sh"
printf 'for x in `%s -G y`; do :; done\n' compgen >"$planted/backtick-space.sh"
printf 'LC_ALL=C %s -A function\n' compgen >"$planted/assignment.sh"
printf 'true; %s -A function\n' compgen >"$planted/semicolon.sh"
printf '%s -A function\n' compgen >"$planted/line-start.sh"
for keyword in while until 'then' else 'do'; do
	printf '%s %s -A function\n' "$keyword" compgen >"$planted/$keyword.sh"
done
planted_hits=$(scan "$planted")
if grep -F /comment.sh: <<<"$planted_hits"; then
	echo "build-time-shell: the scan reports a comment" >&2
	exit 1
fi
for file in "$planted"/*.sh; do
	case $file in */comment.sh) continue ;; esac
	if ! grep -qF "$file:" <<<"$planted_hits"; then
		echo "build-time-shell: the scan misses ${file##*/}, so the tree scan below would pass regardless" >&2
		exit 1
	fi
done

hits=$(scan "$sources"/modules "$sources"/packages "$sources"/scripts "$sources"/tests)
if [ -n "$hits" ]; then
	printf '%s\n' "$hits" >&2
	echo "build-time-shell: compgen needs programmable completion, which the bash a runCommand builder runs is built without; use declare -F or a nullglob array" >&2
	exit 1
fi
echo "no programmable-completion builtins in build-time shell text" >"$out"
