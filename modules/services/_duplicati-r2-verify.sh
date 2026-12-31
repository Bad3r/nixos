# shellcheck shell=bash
# duplicati-r2.nix sets duplicati_cli and puts _duplicati-r2-target-setup.sh in front.
# shellcheck disable=SC2154
args=(
	test "$dest" "${DUPLICATI_R2_VERIFY_SAMPLES:-200}"
	--dbpath="$db_path"
)
for arg in "${extra_args[@]}"; do
	args+=("$arg")
done

set -- "${args[@]}"
rc=0
"$duplicati_cli" "$@" || rc=$?

restore_state_dir_acl
exit "$rc"
