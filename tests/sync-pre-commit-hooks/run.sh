#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
SYNC_SUT="${REPO_ROOT}/scripts/hooks/sync-pre-commit-hooks.sh"
INSTALL_SUT="${REPO_ROOT}/scripts/hooks/install-git-hooks.sh"

for sut in "${SYNC_SUT}" "${INSTALL_SUT}"; do
	if [[ ! -x ${sut} ]]; then
		printf 'run.sh: SUT not executable at %s\n' "${sut}" >&2
		exit 2
	fi
done

TMP_SANDBOX="$(mktemp -d)"
trap 'rm -rf "${TMP_SANDBOX}"' EXIT
export HOME="${TMP_SANDBOX}/home"
export XDG_CACHE_HOME="${TMP_SANDBOX}/cache"
mkdir -p "${HOME}" "${XDG_CACHE_HOME}"

tests_passed=0
tests_ran=()

pass() {
	tests_passed=$((tests_passed + 1))
	tests_ran+=("${FUNCNAME[1]}")
}

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

init_repo() {
	local dir="$1"
	mkdir -p "${dir}/scripts/hooks"
	git -C "${dir}" init -q -b main
	git -C "${dir}" config user.email test@example.invalid
	git -C "${dir}" config user.name "Test User"
	printf '%s\n' 'scripts/hooks/pre-commit-config.yaml' '*.log' >"${dir}/.gitignore"
	printf 'keep\n' >"${dir}/tracked.txt"
	git -C "${dir}" add .gitignore tracked.txt
	git -C "${dir}" commit -q -m "initial commit"
}

write_prek_config() {
	local path="$1"
	local marker="$2"
	local log_file="$3"
	mkdir -p "$(dirname "${path}")"
	cat >"${path}" <<EOF_CFG
repos:
  - repo: local
    hooks:
      - id: test-marker
        name: test-marker
        entry: sh -c 'printf "%s\n" "${marker}" >> "${log_file}"'
        language: system
        always_run: true
        pass_filenames: false
EOF_CFG
}

install_prek_hooks() {
	local repo="$1"
	(
		cd "${repo}"
		prek install -c scripts/hooks/pre-commit-config.yaml -t pre-commit >/dev/null
		prek install -c scripts/hooks/pre-commit-config.yaml -t pre-push >/dev/null
	)
}

test_primary_repo_sync_and_idempotency() {
	local repo="${TMP_SANDBOX}/repo-primary"
	local log_file="${TMP_SANDBOX}/primary.log"
	local hooks_path pre_commit_cmd pre_push_cmd pre_commit_cmd_2 pre_push_cmd_2 hook_list

	init_repo "${repo}"
	write_prek_config "${repo}/scripts/hooks/pre-commit-config.yaml" "primary" "${log_file}"
	install_prek_hooks "${repo}"

	(cd "${repo}" && "${SYNC_SUT}")

	hooks_path="$(git -C "${repo}" config --local --get core.hooksPath)"
	[[ ${hooks_path} == "${repo}/.git/hooks" ]] || fail "expected absolute hooksPath ${repo}/.git/hooks, got ${hooks_path}"
	[[ -f "${repo}/.git/hooks/pre-commit-config.yaml" ]] || fail "fallback config was not copied"
	cmp -s "${repo}/scripts/hooks/pre-commit-config.yaml" "${repo}/.git/hooks/pre-commit-config.yaml" ||
		fail "fallback config content differs from repo config"

	for hook in pre-commit pre-push; do
		[[ ! -e "${repo}/.git/hooks/${hook}" ]] || fail "unexpected hookdir file ${repo}/.git/hooks/${hook}"
		hook_list="$(git -C "${repo}" hook list "${hook}")"
		grep -qxF "prek-managed-${hook}" <<<"${hook_list}" || fail "git hook list ${hook} missing prek-managed-${hook}"
	done

	pre_commit_cmd="$(git -C "${repo}" config --local --get hook.prek-managed-pre-commit.command)"
	pre_push_cmd="$(git -C "${repo}" config --local --get hook.prek-managed-pre-push.command)"
	sh -n <<<"${pre_commit_cmd}" || fail "rewritten pre-commit command failed sh -n"
	sh -n <<<"${pre_push_cmd}" || fail "rewritten pre-push command failed sh -n"

	(cd "${repo}" && "${SYNC_SUT}")
	pre_commit_cmd_2="$(git -C "${repo}" config --local --get hook.prek-managed-pre-commit.command)"
	pre_push_cmd_2="$(git -C "${repo}" config --local --get hook.prek-managed-pre-push.command)"
	[[ ${pre_commit_cmd} == "${pre_commit_cmd_2}" ]] || fail "pre-commit command changed on second sync"
	[[ ${pre_push_cmd} == "${pre_push_cmd_2}" ]] || fail "pre-push command changed on second sync"

	pass
}

test_pre_push_argument_forwarding() {
	local repo="${TMP_SANDBOX}/repo-push-args"
	local log_file="${TMP_SANDBOX}/push-unused.log"
	local args_log="${TMP_SANDBOX}/push-args.log"
	local stub="${TMP_SANDBOX}/prek-stub.sh"
	local pre_push_cmd expected

	init_repo "${repo}"
	write_prek_config "${repo}/scripts/hooks/pre-commit-config.yaml" "push" "${log_file}"
	install_prek_hooks "${repo}"
	(cd "${repo}" && "${SYNC_SUT}")

	cat >"${stub}" <<EOF_STUB
#!/bin/sh
printf '%s\n' "\$@" >"${args_log}"
EOF_STUB
	chmod +x "${stub}"

	pre_push_cmd="$(git -C "${repo}" config --local --get hook.prek-managed-pre-push.command)"
	pre_push_cmd="PREK=${stub};${pre_push_cmd#*;}"
	git -C "${repo}" config --local hook.prek-managed-pre-push.command "${pre_push_cmd}"

	git -C "${repo}" hook run pre-push -- "my remote" "https://example.com/a b"

	expected="$(printf '%s\n' \
		"hook-impl" \
		"--hook-type=pre-push" \
		"--config=${repo}/scripts/hooks/pre-commit-config.yaml" \
		"--" \
		"my remote" \
		"https://example.com/a b")"
	[[ "$(cat "${args_log}")" == "${expected}" ]] || fail "unexpected pre-push args: $(cat "${args_log}")"

	pass
}

test_linked_worktree_fallback_and_local_precedence() {
	local repo="${TMP_SANDBOX}/repo-wt-fallback"
	local wt="${TMP_SANDBOX}/wt-fallback"
	local log_file="${TMP_SANDBOX}/wt-fallback.log"
	local err_log="${TMP_SANDBOX}/wt-missing.err"
	local rc=0

	init_repo "${repo}"
	write_prek_config "${repo}/scripts/hooks/pre-commit-config.yaml" "fallback-config" "${log_file}"
	install_prek_hooks "${repo}"
	(cd "${repo}" && "${SYNC_SUT}")

	git -C "${repo}" worktree add -q "${wt}" -b wt-fallback
	[[ ! -e "${wt}/scripts/hooks/pre-commit-config.yaml" ]] || fail "worktree unexpectedly has local config"

	git -C "${wt}" hook run pre-commit >/dev/null
	[[ "$(cat "${log_file}")" == "fallback-config" ]] || fail "expected fallback-config run, got: $(cat "${log_file}")"

	: >"${log_file}"
	write_prek_config "${wt}/scripts/hooks/pre-commit-config.yaml" "worktree-local-config" "${log_file}"
	git -C "${wt}" hook run pre-commit >/dev/null
	[[ "$(cat "${log_file}")" == "worktree-local-config" ]] || fail "expected worktree-local-config run, got: $(cat "${log_file}")"

	rm -f "${wt}/scripts/hooks/pre-commit-config.yaml" "${repo}/.git/hooks/pre-commit-config.yaml"
	git -C "${wt}" hook run pre-commit >/dev/null 2>"${err_log}" || rc=$?
	[[ ${rc} -ne 0 ]] || fail "expected non-zero exit when both local and fallback configs are absent"
	grep -qF "nix develop" "${err_log}" || fail "missing nix develop hint in error: $(cat "${err_log}")"
	grep -qF "git submodule update --init secrets" "${err_log}" || fail "missing submodule hint in error: $(cat "${err_log}")"

	pass
}

test_linked_worktree_scope_install_and_uninstall() {
	local repo="${TMP_SANDBOX}/repo-wt-scope"
	local wt="${TMP_SANDBOX}/wt-scope"
	local log_file="${TMP_SANDBOX}/wt-scope.log"
	local local_cmd wt_cmd

	init_repo "${repo}"
	write_prek_config "${repo}/scripts/hooks/pre-commit-config.yaml" "repo" "${log_file}"
	install_prek_hooks "${repo}"
	(cd "${repo}" && "${SYNC_SUT}")

	git -C "${repo}" worktree add -q "${wt}" -b wt-scope
	write_prek_config "${wt}/scripts/hooks/pre-commit-config.yaml" "worktree-scoped" "${log_file}"
	install_prek_hooks "${wt}"

	# Override PREK in worktree scope to verify each scope retains its own PREK assignment.
	wt_cmd="$(git -C "${wt}" config --worktree --get hook.prek-managed-pre-commit.command)"
	wt_cmd="PREK=/nonexistent/wt-prek;${wt_cmd#*;}"
	git -C "${wt}" config --worktree hook.prek-managed-pre-commit.command "${wt_cmd}"

	(cd "${wt}" && "${SYNC_SUT}")

	local_cmd="$(git -C "${wt}" config --local --get hook.prek-managed-pre-commit.command)"
	wt_cmd="$(git -C "${wt}" config --worktree --get hook.prek-managed-pre-commit.command)"
	# shellcheck disable=SC2016 # Assert literal shell variables in stored hook commands.
	{
		[[ ${local_cmd} == *'LOCAL_CONFIG="${REPO_TOP}/scripts/hooks/pre-commit-config.yaml"'* ]] ||
			fail "local scope command not wrapped"
		[[ ${local_cmd} != PREK=/nonexistent/wt-prek* ]] ||
			fail "local scope inherited worktree PREK path"
		[[ ${wt_cmd} == PREK=/nonexistent/wt-prek\;* ]] ||
			fail "worktree scope lost its PREK assignment: ${wt_cmd}"
		[[ ${wt_cmd} == *'LOCAL_CONFIG="${REPO_TOP}/scripts/hooks/pre-commit-config.yaml"'* ]] ||
			fail "worktree scope command not wrapped"
	}

	git -C "${wt}" hook run pre-commit >/dev/null
	[[ "$(cat "${log_file}")" == "worktree-scoped" ]] || fail "worktree-scoped hook run failed"

	(
		cd "${wt}"
		prek uninstall -t pre-commit >/dev/null
		prek uninstall -t pre-push >/dev/null
	)
	(
		cd "${repo}"
		prek uninstall -t pre-commit >/dev/null
		prek uninstall -t pre-push >/dev/null
	)

	for scope in --worktree --local; do
		for hook in pre-commit pre-push; do
			if git -C "${wt}" config "${scope}" --get "hook.prek-managed-${hook}.command" >/dev/null 2>&1; then
				fail "hook.prek-managed-${hook}.command remained in ${scope} after uninstall"
			fi
			if git -C "${wt}" config "${scope}" --get-all "hook.prek-managed-${hook}.event" >/dev/null 2>&1; then
				fail "hook.prek-managed-${hook}.event remained in ${scope} after uninstall"
			fi
		done
	done

	pass
}

test_error_paths() {
	local repo="${TMP_SANDBOX}/repo-errors"
	local log_file="${TMP_SANDBOX}/errors.log"
	local err_log="${TMP_SANDBOX}/errors.stderr"
	local rc=0

	init_repo "${repo}"
	write_prek_config "${repo}/scripts/hooks/pre-commit-config.yaml" "err" "${log_file}"
	install_prek_hooks "${repo}"

	# 1. Missing config hook exits non-zero without deleting pre-0.6 prek hookdir file.
	(cd "${repo}" && prek uninstall -t pre-commit >/dev/null)
	printf '#!/bin/sh\n# File generated by prek: https://prek.j178.dev/\nexit 0\n' >"${repo}/.git/hooks/pre-commit"
	rc=0
	(cd "${repo}" && "${SYNC_SUT}") 2>"${err_log}" || rc=$?
	[[ ${rc} -ne 0 ]] || fail "expected failure when pre-commit hook is missing"
	grep -qF "expected Git config hook is missing" "${err_log}" || fail "unexpected missing hook error: $(cat "${err_log}")"
	[[ -f "${repo}/.git/hooks/pre-commit" ]] || fail "pre-0.6 prek hookdir file was deleted when config hook was missing"

	# 2. Non-prek leftover hookdir script exits non-zero with remediation hint and preserves file.
	install_prek_hooks "${repo}"
	printf '#!/bin/sh\nexit 0\n' >"${repo}/.git/hooks/pre-commit"
	rc=0
	(cd "${repo}" && "${SYNC_SUT}") 2>"${err_log}" || rc=$?
	[[ ${rc} -ne 0 ]] || fail "expected failure when stale hookdir pre-commit file exists"
	grep -qF "unexpected hookdir script exists" "${err_log}" || fail "unexpected stale hookdir error: $(cat "${err_log}")"
	grep -qF "rerun 'nix develop'" "${err_log}" || fail "missing remediation hint in stale hookdir error: $(cat "${err_log}")"
	[[ -f "${repo}/.git/hooks/pre-commit" ]] || fail "non-prek hookdir file was deleted"
	rm -f "${repo}/.git/hooks/pre-commit"

	# 2b. Stale pre-0.6 prek hookdir script is removed once config hooks are validated.
	printf '#!/bin/sh\n# File generated by prek: https://prek.j178.dev/\nexit 0\n' >"${repo}/.git/hooks/pre-commit"
	(cd "${repo}" && "${SYNC_SUT}")
	[[ ! -e "${repo}/.git/hooks/pre-commit" ]] || fail "stale pre-0.6 prek hookdir file was not removed"
	[[ "$(git -C "${repo}" hook list pre-commit)" == "prek-managed-pre-commit" ]] ||
		fail "unexpected git hook list pre-commit after stale cleanup: $(git -C "${repo}" hook list pre-commit)"

	# 3. Non-prek command is rejected without overwriting it.
	git -C "${repo}" config --local hook.prek-managed-pre-commit.command "echo custom"
	rc=0
	(cd "${repo}" && "${SYNC_SUT}") 2>"${err_log}" || rc=$?
	[[ ${rc} -ne 0 ]] || fail "expected failure for non-prek hook command"
	[[ "$(git -C "${repo}" config --local --get hook.prek-managed-pre-commit.command)" == "echo custom" ]] ||
		fail "non-prek command was overwritten"

	# 3b. Event list lacking the hook's own stage is rejected.
	# shellcheck disable=SC2016 # Literal $PREK in stored hook command.
	git -C "${repo}" config --local hook.prek-managed-pre-commit.command 'PREK=prek; exec "$PREK" hook-impl --hook-type=pre-commit --'
	git -C "${repo}" config --local --replace-all hook.prek-managed-pre-commit.event pre-merge-commit
	rc=0
	(cd "${repo}" && "${SYNC_SUT}") 2>"${err_log}" || rc=$?
	[[ ${rc} -ne 0 ]] || fail "expected failure when pre-commit event is missing"
	grep -qF "missing expected event pre-commit" "${err_log}" || fail "unexpected event error: $(cat "${err_log}")"
	git -C "${repo}" config --local --replace-all hook.prek-managed-pre-commit.event pre-commit

	# 3c. prek command without a PREK assignment is rejected without overwriting it.
	git -C "${repo}" config --local hook.prek-managed-pre-commit.command 'exec prek hook-impl --hook-type=pre-commit --'
	rc=0
	(cd "${repo}" && "${SYNC_SUT}") 2>"${err_log}" || rc=$?
	[[ ${rc} -ne 0 ]] || fail "expected failure for missing PREK assignment"
	grep -qF "missing PREK assignment" "${err_log}" || fail "unexpected PREK error: $(cat "${err_log}")"
	[[ "$(git -C "${repo}" config --local --get hook.prek-managed-pre-commit.command)" == 'exec prek hook-impl --hook-type=pre-commit --' ]] ||
		fail "command missing PREK assignment was unexpectedly overwritten"

	# 4. install-git-hooks.sh refuses pre-commit and pre-push, installs auxiliary hooks.
	mkdir -p "${repo}/scripts/hooks/git"
	printf '#!/bin/sh\nexit 0\n' >"${repo}/scripts/hooks/git/pre-commit"
	rc=0
	(cd "${repo}" && "${INSTALL_SUT}") 2>"${err_log}" || rc=$?
	[[ ${rc} -ne 0 ]] || fail "install-git-hooks.sh did not refuse pre-commit"
	grep -qF "refusing to install hookdir script for prek-managed hook: pre-commit" "${err_log}" ||
		fail "unexpected install-git-hooks error for pre-commit: $(cat "${err_log}")"
	rm -f "${repo}/scripts/hooks/git/pre-commit"

	printf '#!/bin/sh\nexit 0\n' >"${repo}/scripts/hooks/git/pre-push"
	rc=0
	(cd "${repo}" && "${INSTALL_SUT}") 2>"${err_log}" || rc=$?
	[[ ${rc} -ne 0 ]] || fail "install-git-hooks.sh did not refuse pre-push"
	grep -qF "refusing to install hookdir script for prek-managed hook: pre-push" "${err_log}" ||
		fail "unexpected install-git-hooks error for pre-push: $(cat "${err_log}")"
	rm -f "${repo}/scripts/hooks/git/pre-push"

	printf '#!/bin/sh\nexit 0\n' >"${repo}/scripts/hooks/git/post-checkout"
	(cd "${repo}" && "${INSTALL_SUT}")
	[[ -x "${repo}/.git/hooks/post-checkout" ]] || fail "post-checkout hook was not installed"

	pass
}

test_partial_copy() {
	TMPDIR="${TMP_SANDBOX}" bash "${SCRIPT_DIR}/partial-copy.sh"
	pass
}

test_partial_copy
test_primary_repo_sync_and_idempotency
test_pre_push_argument_forwarding
test_linked_worktree_fallback_and_local_precedence
test_linked_worktree_scope_install_and_uninstall
test_error_paths

missing=()
while IFS= read -r line; do
	fn="${line##* }"
	[[ ${fn} == test_* ]] || continue
	ran=0
	for name in "${tests_ran[@]}"; do
		if [[ ${name} == "${fn}" ]]; then
			ran=1
			break
		fi
	done
	[[ ${ran} -eq 1 ]] || missing+=("${fn}")
done < <(declare -F)

if [[ ${#missing[@]} -gt 0 ]]; then
	printf 'run.sh: defined but never reached pass: %s\n' "${missing[*]}" >&2
	printf 'run.sh: add it to the invocation list above, or delete it.\n' >&2
	exit 1
fi

printf '%d passed\n' "${tests_passed}"
