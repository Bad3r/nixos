#!/usr/bin/env bash
# shellcheck shell=bash
# Exercises scripts/hooks/git/post-checkout against throwaway local git
# repositories and nested submodules, covering flag gating, recursive init,
# inactive skipping, linked-worktree --reference alternates, missing-reference
# fallback, failing submodule continuation, and repos without .gitmodules.
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="${SCRIPT_DIR}/../../scripts/hooks/git/post-checkout"

if [[ ! -f ${SUT} ]]; then
	printf 'run.sh: SUT not found at %s\n' "${SUT}" >&2
	exit 2
fi

TMP_SANDBOX="$(mktemp -d)"
trap 'rm -rf "${TMP_SANDBOX}"' EXIT

export GIT_CONFIG_GLOBAL="${TMP_SANDBOX}/gitconfig"
export GIT_CONFIG_SYSTEM=/dev/null
cat >"${GIT_CONFIG_GLOBAL}" <<'EOF_CFG'
[protocol "file"]
	allow = always
[user]
	name = Test User
	email = test@example.invalid
[commit]
	gpgsign = false
EOF_CFG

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

init_fixtures() {
	NESTED_REPO="${TMP_SANDBOX}/upstream-nested"
	SUB_A_REPO="${TMP_SANDBOX}/upstream-sub-a"
	SUB_B_REPO="${TMP_SANDBOX}/upstream-sub-b"
	SUPER_REPO="${TMP_SANDBOX}/upstream-super"

	git init -q -b main "${NESTED_REPO}"
	printf 'nested\n' >"${NESTED_REPO}/nested.txt"
	git -C "${NESTED_REPO}" add nested.txt
	git -C "${NESTED_REPO}" commit -q -m "nested"

	git init -q -b main "${SUB_A_REPO}"
	printf 'sub-a\n' >"${SUB_A_REPO}/marker.txt"
	git -C "${SUB_A_REPO}" add marker.txt
	git -C "${SUB_A_REPO}" commit -q -m "sub-a"
	git -C "${SUB_A_REPO}" submodule add -q "${NESTED_REPO}" nested
	git -C "${SUB_A_REPO}" commit -q -m "add nested"

	git init -q -b main "${SUB_B_REPO}"
	printf 'sub-b\n' >"${SUB_B_REPO}/marker.txt"
	git -C "${SUB_B_REPO}" add marker.txt
	git -C "${SUB_B_REPO}" commit -q -m "sub-b"

	git init -q -b main "${SUPER_REPO}"
	printf 'super\n' >"${SUPER_REPO}/README.md"
	git -C "${SUPER_REPO}" add README.md
	git -C "${SUPER_REPO}" commit -q -m "super"
	git -C "${SUPER_REPO}" submodule add -q "${SUB_A_REPO}" sub-a
	git -C "${SUPER_REPO}" submodule add -q "${SUB_B_REPO}" sub-b
	git -C "${SUPER_REPO}" commit -q -m "add submodules"
}

clone_fresh() {
	local dest="$1"
	git clone -q "${SUPER_REPO}" "${dest}"
	install -m 0755 "${SUT}" "${dest}/.git/hooks/post-checkout"
}

test_file_checkout_flag_zero_is_noop() {
	local repo="${TMP_SANDBOX}/case-flag0"
	local head_sha
	clone_fresh "${repo}"
	head_sha="$(git -C "${repo}" rev-parse HEAD)"

	(cd "${repo}" && bash "${SUT}" "${head_sha}" "${head_sha}" 0)
	[[ ! -e "${repo}/sub-a/marker.txt" ]] || fail "flag=0 unexpectedly initialized sub-a"
	[[ ! -e "${repo}/sub-b/marker.txt" ]] || fail "flag=0 unexpectedly initialized sub-b"

	pass
}

test_branch_checkout_initializes_active_submodules_recursively() {
	local repo="${TMP_SANDBOX}/case-recursive"
	local head_sha
	clone_fresh "${repo}"
	head_sha="$(git -C "${repo}" rev-parse HEAD)"

	(cd "${repo}" && bash "${SUT}" "${head_sha}" "${head_sha}" 1)
	[[ -f "${repo}/sub-a/marker.txt" ]] || fail "sub-a was not initialized"
	[[ -f "${repo}/sub-a/nested/nested.txt" ]] || fail "nested submodule was not initialized recursively"
	[[ -f "${repo}/sub-b/marker.txt" ]] || fail "sub-b was not initialized"

	pass
}

test_inactive_submodule_is_skipped() {
	local repo="${TMP_SANDBOX}/case-inactive"
	local head_sha
	clone_fresh "${repo}"
	git -C "${repo}" config submodule.sub-b.active false
	head_sha="$(git -C "${repo}" rev-parse HEAD)"

	(cd "${repo}" && bash "${SUT}" "${head_sha}" "${head_sha}" 1)
	[[ -f "${repo}/sub-a/marker.txt" ]] || fail "active sub-a was not initialized"
	[[ ! -e "${repo}/sub-b/marker.txt" ]] || fail "inactive sub-b was unexpectedly initialized"

	pass
}

test_linked_worktree_borrows_objects_via_reference() {
	local primary="${TMP_SANDBOX}/case-wt-ref-primary"
	local wt="${TMP_SANDBOX}/case-wt-ref-linked"
	local wt_git_dir alternates expected_objects old_sub next_super
	clone_fresh "${primary}"
	git -C "${primary}" submodule update --init --recursive -q

	git -C "${primary}" worktree add -q "${wt}" -b wt-ref
	[[ -f "${wt}/sub-a/marker.txt" ]] || fail "linked worktree missing sub-a"
	[[ -f "${wt}/sub-a/nested/nested.txt" ]] || fail "linked worktree missing nested submodule"

	wt_git_dir="$(git -C "${wt}" rev-parse --absolute-git-dir)"
	alternates="${wt_git_dir}/modules/sub-a/objects/info/alternates"
	expected_objects="${primary}/.git/modules/sub-a/objects"
	[[ -f ${alternates} ]] || fail "missing alternates file at ${alternates}"
	grep -qxF -- "${expected_objects}" "${alternates}" ||
		fail "alternates (${alternates}) did not reference ${expected_objects}: $(cat "${alternates}")"

	old_sub="$(git -C "${primary}/sub-a" rev-parse HEAD^)"
	git -C "${primary}" update-index --cacheinfo "160000,${old_sub},sub-a"
	git -C "${primary}" commit -qm "pin older sub-a"
	next_super="$(git -C "${primary}" rev-parse HEAD)"
	git -C "${wt}" checkout -q -b wt-ref-2 "${next_super}"
	[[ "$(git -C "${wt}/sub-a" rev-parse HEAD)" == "${old_sub}" ]] ||
		fail "branch checkout left sub-a at the previous gitlink"

	pass
}

test_linked_worktree_without_primary_submodule_falls_back_cleanly() {
	local primary="${TMP_SANDBOX}/case-wt-noref-primary"
	local wt="${TMP_SANDBOX}/case-wt-noref-linked"
	clone_fresh "${primary}"
	[[ ! -d "${primary}/.git/modules/sub-a" ]] || fail "fixture unexpectedly initialized primary sub-a"

	git -C "${primary}" worktree add -q "${wt}" -b wt-noref
	[[ -f "${wt}/sub-a/marker.txt" ]] || fail "linked worktree fallback did not initialize sub-a"
	[[ -f "${wt}/sub-b/marker.txt" ]] || fail "linked worktree fallback did not initialize sub-b"

	pass
}

test_failed_submodule_warns_and_continues() {
	local repo="${TMP_SANDBOX}/case-fail-continue"
	local err="${TMP_SANDBOX}/case-fail-continue.err"
	local sub_a_sha head_sha
	git init -q -b main "${repo}"
	sub_a_sha="$(git -C "${SUB_A_REPO}" rev-parse HEAD)"
	git -C "${repo}" update-index --add --cacheinfo "160000,${sub_a_sha},broken"
	git -C "${repo}" update-index --add --cacheinfo "160000,${sub_a_sha},sub-a"
	cat >"${repo}/.gitmodules" <<EOF_MODS
[submodule "broken"]
	path = broken
	url = /nonexistent/repo
[submodule "sub-a"]
	path = sub-a
	url = ${SUB_A_REPO}
EOF_MODS
	git -C "${repo}" add .gitmodules
	git -C "${repo}" commit -q -m "broken before sub-a"
	head_sha="$(git -C "${repo}" rev-parse HEAD)"

	(cd "${repo}" && bash "${SUT}" "${head_sha}" "${head_sha}" 1) 2>"${err}"
	grep -qF -- "post-checkout: submodule update failed for broken (continuing)" "${err}" ||
		fail "missing warning for broken submodule: $(cat "${err}")"
	[[ -f "${repo}/sub-a/marker.txt" ]] || fail "sub-a was not initialized after broken submodule failed"

	pass
}

test_repo_without_gitmodules_exits_zero() {
	local repo="${TMP_SANDBOX}/case-plain"
	local err="${TMP_SANDBOX}/case-plain.err"
	local head_sha
	git init -q -b main "${repo}"
	printf 'plain\n' >"${repo}/README.md"
	git -C "${repo}" add README.md
	git -C "${repo}" commit -q -m "plain"
	head_sha="$(git -C "${repo}" rev-parse HEAD)"

	(cd "${repo}" && bash "${SUT}" "${head_sha}" "${head_sha}" 1) 2>"${err}"
	[[ ! -s ${err} ]] || fail "expected empty stderr without .gitmodules, got: $(cat "${err}")"

	pass
}

init_fixtures
test_file_checkout_flag_zero_is_noop
test_branch_checkout_initializes_active_submodules_recursively
test_inactive_submodule_is_skipped
test_linked_worktree_borrows_objects_via_reference
test_linked_worktree_without_primary_submodule_falls_back_cleanly
test_failed_submodule_warns_and_continues
test_repo_without_gitmodules_exits_zero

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
