# shellcheck shell=bash
# modules/agents/antigravity-cli/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2016,SC2154
set -euo pipefail
export HOME="$TMPDIR/home"
export XDG_DATA_HOME="$TMPDIR/xdg"
mkdir -p "$HOME" "$XDG_DATA_HOME"

# 1. Nested PATH strips the wrapper dir (even with trailing slash) while keeping rm shim first,
# and empty PATH still runs.
got_path="$(PATH="$wrapper_dir/:$rm_shim_dir:$coreutils_dir" \
	"$wrapper_dir"/bash -c 'printf "%s" "$PATH"')"
empty_path_out="$(PATH="" "$wrapper_dir"/bash -c 'printf ok')"
if [ "$empty_path_out" != "ok" ]; then
	echo "FAIL: empty PATH invocation returned '$empty_path_out'" >&2
	exit 1
fi
case ":$got_path:" in
*":$wrapper_dir:"*)
	echo "FAIL: wrapper dir remained in nested PATH: $got_path" >&2
	exit 1
	;;
esac
case "$got_path" in
"$rm_shim_dir:"* | "$rm_shim_dir") ;;
*)
	echo "FAIL: rm shim not first on PATH: $got_path" >&2
	exit 1
	;;
esac

# 1b. Non--c long/multi-arg options work, -o errexit -c stays wrapped, and wrapper env does not leak.
norc_out="$(PATH="$wrapper_dir:$coreutils_dir" \
	"$wrapper_dir"/bash -norc /dev/stdin <<<'printf norc-ok')"
if [ "$norc_out" != "norc-ok" ]; then
	echo "FAIL: -norc stdin returned '$norc_out'" >&2
	exit 1
fi
errexit_rm="$(PATH="$wrapper_dir:$rm_shim_dir:$coreutils_dir" \
	"$wrapper_dir"/bash -o errexit -c 'type -t rm')"
if [ "$errexit_rm" != "function" ]; then
	echo "FAIL: -o errexit -c type -t rm returned '$errexit_rm'" >&2
	exit 1
fi
for cluster in "-euo pipefail -c" "-ceuo pipefail" "-Ooc extglob pipefail" "-o pipefail +xo posix -c"; do
	read -ra cluster_args <<<"$cluster"
	cluster_rm="$(PATH="$wrapper_dir:$rm_shim_dir:$coreutils_dir" \
		"$wrapper_dir"/bash "${cluster_args[@]}" 'type -t rm; shopt -qo pipefail')" || cluster_rm="status $?"
	if [ "$cluster_rm" != "function" ]; then
		echo "FAIL: $cluster type -t rm returned '$cluster_rm'" >&2
		exit 1
	fi
done
dash_arg_out="$(PATH="$wrapper_dir:$coreutils_dir" \
	"$wrapper_dir"/bash -c 'printf "%s:%s:%s" "${ANTIGRAVITY_WRAPPED_COMMAND-clean}" "$0" "$1"' arg0 -foo)"
if [ "$dash_arg_out" != "clean:arg0:-foo" ]; then
	echo "FAIL: env/arg check returned '$dash_arg_out'" >&2
	exit 1
fi

# 1c. The managed ADC key path stays out of run_command; any other value passes through.
managed_adc="$XDG_DATA_HOME/$adc_relative_path"
for adc_case in "$managed_adc:UNSET" "/other/adc.json:/other/adc.json"; do
	adc_in="${adc_case%:*}"
	adc_want="${adc_case##*:}"
	adc_got="$(GOOGLE_APPLICATION_CREDENTIALS="$adc_in" \
		PATH="$wrapper_dir:$coreutils_dir" \
		"$wrapper_dir"/bash -c 'printf "%s" "${GOOGLE_APPLICATION_CREDENTIALS-UNSET}"')"
	if [ "$adc_got" != "$adc_want" ]; then
		echo "FAIL: GOOGLE_APPLICATION_CREDENTIALS=$adc_in reached run_command as '$adc_got', want '$adc_want'" >&2
		exit 1
	fi
done

# 2. ANTIGRAVITY_CONVERSATION_ID creates per-session TMPDIR under scratchDir.
writable_scratch="$TMPDIR/writable-scratch"
mkdir -p "$writable_scratch"
fallback_tmp="$(TMPDIR="/nonexistent/scratch" \
	ANTIGRAVITY_CONVERSATION_ID="conv-123" \
	PATH="$wrapper_dir:$coreutils_dir" \
	"$wrapper_dir"/bash -c 'printf "%s" "$TMPDIR"')"
if [ "$fallback_tmp" != "/tmp" ]; then
	echo "FAIL: expected /tmp fallback, got '$fallback_tmp'" >&2
	exit 1
fi

wrapper_copy="$TMPDIR/bash-wrapper"
sed "s|/nonexistent/agy-shell-check-missing|$writable_scratch|g" \
	"$wrapper_dir/bash" >"$wrapper_copy"
chmod +x "$wrapper_copy"
session_tmp="$(ANTIGRAVITY_CONVERSATION_ID="conv-123" \
	PATH="$TMPDIR:$coreutils_dir" \
	"$wrapper_copy" -c 'printf "%s" "$TMPDIR"')"
if [ "$session_tmp" != "$writable_scratch/sessions/conv-123" ] || [ ! -d "$session_tmp" ]; then
	echo "FAIL: expected session TMPDIR under '$writable_scratch/sessions/conv-123', got '$session_tmp'" >&2
	exit 1
fi

# 3. Bare rm and command rm route through rip to the trash instead of unlinking permanently.
work="$TMPDIR/work"
mkdir -p "$work"
touch "$work/a" "$work/b"
mkdir "$work/c"
touch "$work/c/f"
PATH="$wrapper_dir:$rm_shim_dir:$PATH" \
	"$wrapper_dir"/bash -c "rm '$work/a' && command rm -f '$work/b' && rm -rf --one-file-system -- '$work/c'"
if [ -e "$work/a" ] || [ -e "$work/b" ] || [ -e "$work/c" ]; then
	echo "FAIL: removed files still present in $work" >&2
	exit 1
fi
if [ ! -e "$XDG_DATA_HOME/Trash/files/a" ] || [ ! -e "$XDG_DATA_HOME/Trash/files/b" ] || [ ! -e "$XDG_DATA_HOME/Trash/files/c/f" ]; then
	echo "FAIL: trashed files missing in $XDG_DATA_HOME/Trash/files" >&2
	exit 1
fi

# 3b. rip's own modes stay out of reach: the shim rejects them and keeps the trash.
for opt in --empty-trash -u -s --graveyard; do
	if "$rm_shim_dir"/rm "$opt" --force x 2>/dev/null; then
		echo "FAIL: rm shim accepted $opt" >&2
		exit 1
	fi
done
"$rm_shim_dir"/rm -f -- --empty-trash
if [ ! -e "$XDG_DATA_HOME/Trash/files/a" ]; then
	echo "FAIL: trash emptied through the rm shim" >&2
	exit 1
fi

# 3c. rip keeps mount points, and with --one-file-system any operand holding one, on tmpfs fixtures.
mkdir "$work/mounts"
"$unshare" --user --map-root-user --mount "$mount_guard" "$work/mounts"

echo "ok: antigravity-cli shell wrapper" >"$out"
