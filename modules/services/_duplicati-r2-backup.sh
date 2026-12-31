# shellcheck shell=bash
# duplicati-r2.nix sets duplicati_cli and puts _duplicati-r2-target-setup.sh in front.
# shellcheck disable=SC2154
path=$(jq -r '.path // empty' <<<"$target_json")
if [ -z "$path" ]; then
	echo "Duplicati R2: target $slug missing path" >&2
	exit 1
fi

retention=$(jq -r '.retention // empty' <<<"$target_json")

args=(
	backup "$dest" "$path"
	--backup-name="duplicati-r2-$db_slug"
	--dbpath="$db_path"
	--full-result
)

if [ -n "$retention" ]; then
	if [[ "$retention" == *:* ]]; then
		args+=("--retention-policy=$retention")
	else
		args+=("--keep-time=$retention")
	fi
fi

for arg in "${extra_args[@]}"; do
	args+=("$arg")
done

set -- "${args[@]}"
rc=0
"$duplicati_cli" "$@" || rc=$?
# Exit status 1 means the backup succeeded and no file had changed.
if [ "$rc" -eq 1 ]; then
	rc=0
fi

restore_state_dir_acl
exit "$rc"
