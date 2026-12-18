#!/usr/bin/env bash
set -Eeu -o pipefail

error_msg() {
	printf 'prek hook sync: %s\n' "$1" >&2
}

require_cmd() {
	local cmd="$1"
	if ! command -v "${cmd}" >/dev/null 2>&1; then
		error_msg "required command not found: ${cmd}"
		exit 1
	fi
}

config_has_exact_line() {
	local needle="$1"
	local haystack="$2"
	local line

	while IFS= read -r line; do
		if [[ ${line} == "${needle}" ]]; then
			return 0
		fi
	done <<<"${haystack}"

	return 1
}

rewrite_hook_command() {
	local current_cmd="$1"
	local hook_type="$2"
	local prek_assign rewritten_cmd

	if [[ ${current_cmd} != *"hook-impl"* || ${current_cmd} != *"--hook-type=${hook_type}"* ]]; then
		error_msg "hook command does not look like a prek-managed hook for ${hook_type}"
		return 1
	fi

	if [[ ${current_cmd} =~ ^(PREK=[^;]+)\; ]]; then
		prek_assign="${BASH_REMATCH[1]}"
	else
		error_msg "hook command missing PREK assignment for ${hook_type}"
		return 1
	fi

	# Intentional literal variables for the generated sh -c hook command.
	# shellcheck disable=SC2016
	{
		rewritten_cmd="${prek_assign}; "
		rewritten_cmd+='[ -x "$PREK" ] || PREK=prek; '
		rewritten_cmd+='REPO_TOP="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; '
		rewritten_cmd+='LOCAL_CONFIG="${REPO_TOP}/scripts/hooks/pre-commit-config.yaml"; '
		rewritten_cmd+='FALLBACK_CONFIG="$(git rev-parse --path-format=absolute --git-common-dir)/hooks/pre-commit-config.yaml"; '
		rewritten_cmd+='if [ -f "${LOCAL_CONFIG}" ]; then HOOK_CONFIG="${LOCAL_CONFIG}"; '
		rewritten_cmd+='elif [ -f "${FALLBACK_CONFIG}" ]; then HOOK_CONFIG="${FALLBACK_CONFIG}"; '
		rewritten_cmd+='else printf '\''%s\n'\'' "prek hook: missing scripts/hooks/pre-commit-config.yaml; run '\''nix develop'\'' in this worktree, after '\''git submodule update --init secrets'\'' if Nix cannot fetch secrets." >&2; exit 1; fi; '
		# Git appends the hook arguments automatically when executing hook.<name>.command via sh -c.
		rewritten_cmd+="exec \"\$PREK\" hook-impl --hook-type=${hook_type} --config=\"\${HOOK_CONFIG}\" --"
	}

	printf '%s\n' "${rewritten_cmd}"
}

main() {
	require_cmd git
	require_cmd readlink

	if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
		error_msg "must be run from within a git worktree"
		exit 1
	fi

	local repo_root git_common_dir hooks_dir config_file abs_config fallback_config
	local hook scope current_cmd events rewritten_cmd hook_list effective_cmd
	local -i found_scopes
	local -a scopes

	repo_root="$(git rev-parse --show-toplevel)"
	git_common_dir="$(readlink -f "$(git rev-parse --git-common-dir)")"
	hooks_dir="${git_common_dir}/hooks"
	config_file="scripts/hooks/pre-commit-config.yaml"

	cd "${repo_root}"

	if [[ ! -e ${config_file} ]]; then
		error_msg "${config_file} is missing. Run 'nix develop' to generate it, then retry. If Nix cannot fetch the secrets submodule, run 'git submodule update --init secrets' first."
		exit 1
	fi

	abs_config="$(readlink -f "${config_file}" 2>/dev/null || true)"
	if [[ -z ${abs_config} || ! -f ${abs_config} ]]; then
		error_msg "unable to resolve ${config_file} to a valid file (resolved: '${abs_config:-<empty>}')"
		exit 1
	fi

	case "${abs_config}" in
	/*) ;;
	*)
		error_msg "resolved config path is not absolute: ${abs_config}"
		exit 1
		;;
	esac

	# Linked worktrees share auxiliary hookdir scripts (e.g. post-checkout) and the
	# fallback pre-commit config from the common hooks directory.
	mkdir -p "${hooks_dir}"
	git config --local core.hooksPath "${hooks_dir}"
	fallback_config="${hooks_dir}/pre-commit-config.yaml"
	cp -f "${abs_config}" "${fallback_config}"

	scopes=(--local)
	if [[ "$(git config --bool --get extensions.worktreeConfig 2>/dev/null || echo false)" == "true" ]]; then
		scopes+=(--worktree)
	fi

	for hook in pre-commit pre-push; do
		if [[ -e ${hooks_dir}/${hook} ]]; then
			error_msg "unexpected hookdir script exists for config-managed hook: ${hooks_dir}/${hook}"
			exit 1
		fi

		found_scopes=0
		for scope in "${scopes[@]}"; do
			current_cmd="$(git config "${scope}" --get "hook.prek-managed-${hook}.command" 2>/dev/null || true)"
			if [[ -z ${current_cmd} ]]; then
				continue
			fi

			events="$(git config "${scope}" --get-all "hook.prek-managed-${hook}.event" 2>/dev/null || true)"
			if ! config_has_exact_line "${hook}" "${events}"; then
				error_msg "hook.prek-managed-${hook}.event (${scope}) missing expected event ${hook}"
				exit 1
			fi

			rewritten_cmd="$(rewrite_hook_command "${current_cmd}" "${hook}")"
			if [[ ${rewritten_cmd} != "${current_cmd}" ]]; then
				git config "${scope}" "hook.prek-managed-${hook}.command" "${rewritten_cmd}"
			fi
			found_scopes=$((found_scopes + 1))
		done

		if [[ ${found_scopes} -eq 0 ]]; then
			error_msg "expected Git config hook is missing: hook.prek-managed-${hook}.command"
			exit 1
		fi

		hook_list="$(git hook list "${hook}" 2>/dev/null || true)"
		if ! config_has_exact_line "prek-managed-${hook}" "${hook_list}"; then
			error_msg "git hook list ${hook} missing prek-managed-${hook}"
			exit 1
		fi

		effective_cmd="$(git config --get "hook.prek-managed-${hook}.command" 2>/dev/null || true)"
		# shellcheck disable=SC2016 # Match literal variable references inside the stored command.
		if [[ ${effective_cmd} != *'LOCAL_CONFIG="${REPO_TOP}/scripts/hooks/pre-commit-config.yaml"'* ]]; then
			error_msg "hook.prek-managed-${hook}.command missing local config resolution logic"
			exit 1
		fi

		# shellcheck disable=SC2016 # Match literal variable references inside the stored command.
		if [[ ${effective_cmd} != *'FALLBACK_CONFIG="$(git rev-parse --path-format=absolute --git-common-dir)/hooks/pre-commit-config.yaml"'* ]]; then
			error_msg "hook.prek-managed-${hook}.command missing shared fallback config logic"
			exit 1
		fi

		if [[ ${effective_cmd} != *"hook-impl"* || ${effective_cmd} != *"--hook-type=${hook}"* ]]; then
			error_msg "hook.prek-managed-${hook}.command missing expected hook-impl invocation"
			exit 1
		fi
	done
}

main "$@"
