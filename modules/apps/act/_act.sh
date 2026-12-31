# shellcheck shell=bash
# nixos.nix sets act.
# shellcheck disable=SC2154

prev=""
for arg in "$@"; do
	name="${arg^^}"
	case "$prev" in
	-s | --secret) name="--SECRET=$name" ;;
	esac
	case "$name" in
	--SECRET-FILE | --SECRET-FILE=* | --SECRET=GITHUB_TOKEN | --SECRET=GITHUB_TOKEN=* | -SGITHUB_TOKEN | -SGITHUB_TOKEN=* | -S=GITHUB_TOKEN | -S=GITHUB_TOKEN=*)
		exec "$act" "$@"
		;;
	esac
	prev="$arg"
done

if ! gh auth token >/dev/null; then
	echo "act: no GitHub token from 'gh auth token'; run 'gh auth login', or pass -s GITHUB_TOKEN or --secret-file" >&2
	exit 1
fi
exec "$act" "$@"
