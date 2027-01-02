#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="${SCRIPT_DIR}/../../scripts/prune-stale-worktrees.sh"

if [[ ! -x ${SUT} ]]; then
	printf 'run.sh: SUT not executable at %s\n' "${SUT}" >&2
	exit 2
fi

tmpdir="$(mktemp -d)"
cleanup() {
	if [[ -d ${tmpdir} ]]; then
		chmod -R u+w "${tmpdir}"
		rm -r "${tmpdir}"
	fi
}
trap cleanup EXIT

# Isolate from the operator's real environment and git configuration.
export HOME="${tmpdir}/home"
mkdir -p "${HOME}"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
export GIT_TERMINAL_PROMPT=0

tests_passed=0

pass() {
	tests_passed=$((tests_passed + 1))
}

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	if [[ -n ${2:-} && -f ${2:-} ]]; then
		printf '%s\n' '--- SUT output ---' >&2
		cat "$2" >&2
		printf '%s\n' '------------------' >&2
	fi
	exit 1
}

init_repo_config() {
	git -C "$1" config user.email tests@example.invalid
	git -C "$1" config user.name "prune-stale-worktrees tests"
}

# make_fixture <name>
# Creates a bare origin, a clone acting as the primary checkout, and a
# worktree root. Sets globals: origin, repo, root.
make_fixture() {
	local name seed
	name="$1"
	seed="${tmpdir}/${name}-seed"
	origin="${tmpdir}/${name}-origin.git"
	repo="${tmpdir}/${name}-repo"
	root="${tmpdir}/${name}-trees"

	git init -q -b main "${seed}"
	init_repo_config "${seed}"
	printf '%s\n' readme >"${seed}/README.md"
	printf '%s\n' '{"nodes":{}}' >"${seed}/flake.lock"
	git -C "${seed}" add .
	git -C "${seed}" commit -q -m "initial commit"
	git clone -q --bare "${seed}" "${origin}"
	git clone -q "${origin}" "${repo}"
	init_repo_config "${repo}"
	mkdir -p "${root}"
}

# add_worktree_branch <branch> <worktree-path> [push]
# Creates <branch> in ${repo} checked out at <worktree-path>.
add_worktree_branch() {
	local branch worktree push
	branch="$1"
	worktree="$2"
	push="${3:-push}"

	mkdir -p "$(dirname "${worktree}")"
	git -C "${repo}" worktree add -q -b "${branch}" "${worktree}"
	if [[ ${push} == push ]]; then
		git -C "${worktree}" push -q -u origin "${branch}"
	fi
}

# delete_on_origin <branch>
# Deletes the branch on the bare origin without touching the clone's
# remote-tracking refs, mimicking a remote-side deletion after PR merge.
delete_on_origin() {
	git -C "${origin}" update-ref -d "refs/heads/$1"
}

# run_sut <output-file> <args...>
run_sut() {
	local out
	out="$1"
	shift
	if "${SUT}" "$@" >"${out}" 2>&1; then
		sut_status=0
	else
		sut_status=$?
	fi
}

assert_contains() {
	local file pattern label
	file="$1"
	pattern="$2"
	label="$3"
	if ! grep -Eq "${pattern}" "${file}"; then
		fail "${label}: output does not match '${pattern}'" "${file}"
	fi
}

assert_not_contains() {
	local file pattern label
	file="$1"
	pattern="$2"
	label="$3"
	if grep -Eq "${pattern}" "${file}"; then
		fail "${label}: output unexpectedly matches '${pattern}'" "${file}"
	fi
}

assert_branch_exists() {
	git -C "${repo}" show-ref --verify --quiet "refs/heads/$1" ||
		fail "$2: branch $1 missing"
}

assert_branch_absent() {
	! git -C "${repo}" show-ref --verify --quiet "refs/heads/$1" ||
		fail "$2: branch $1 still exists"
}

assert_dir_exists() {
	[[ -d $1 ]] || fail "$2: directory $1 missing"
}

assert_dir_absent() {
	[[ ! -e $1 ]] || fail "$2: directory $1 still exists"
}

assert_backup_ref() {
	local branch expected_sha label refs
	branch="$1"
	expected_sha="$2"
	label="$3"
	refs="$(git -C "${repo}" for-each-ref --format='%(objectname)' "refs/prune-backup/${branch}/**")"
	if [[ -z ${refs} ]]; then
		refs="$(git -C "${repo}" for-each-ref --format='%(objectname)' "refs/prune-backup/${branch}/*")"
	fi
	[[ -n ${refs} ]] || fail "${label}: no backup ref for ${branch}"
	if [[ -n ${expected_sha} ]]; then
		grep -q "${expected_sha}" <<<"${refs}" ||
			fail "${label}: backup ref for ${branch} does not point at ${expected_sha}"
	fi
}

test_dry_run_reports_and_preserves() {
	local out wt
	make_fixture dryrun
	wt="${root}/proj/feat-alpha"
	add_worktree_branch feat/alpha "${wt}"
	delete_on_origin feat/alpha

	out="${tmpdir}/dryrun.out"
	run_sut "${out}" --root "${root}"

	[[ ${sut_status} -eq 0 ]] || fail "dry-run: expected exit 0, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/alpha .*state=would-remove" "dry-run"
	assert_dir_exists "${wt}" "dry-run"
	assert_branch_exists feat/alpha "dry-run"
	pass
}

test_dry_run_changes_no_ref() {
	local out before
	make_fixture dryrefs
	add_worktree_branch feat/gone "${root}/proj/gone"
	add_worktree_branch feat/recreated "${root}/proj/recreated"
	add_worktree_branch feat/merged "${root}/proj/merged"
	git -C "${root}/proj/merged" commit -q --allow-empty -m "merged on the remote"
	git -C "${root}/proj/merged" push -q origin feat/merged:main
	git -C "${root}/proj/recreated" fetch -q origin
	# The remote has these states, but the tracking refs do not show them yet.
	git -C "${repo}" update-ref refs/remotes/origin/main main
	git -C "${repo}" update-ref -d refs/remotes/origin/feat/recreated
	git -C "${repo}" symbolic-ref -d refs/remotes/origin/HEAD
	delete_on_origin feat/gone
	delete_on_origin feat/merged
	git clone -q --bare "${origin}" "${tmpdir}/dryrefs-second.git"
	git -C "${repo}" remote add second "${tmpdir}/dryrefs-second.git"
	git -C "${repo}" config fetch.parallel 2
	before="$(git -C "${repo}" for-each-ref)"

	out="${tmpdir}/dryrefs.out"
	run_sut "${out}" --root "${root}"
	[[ ${sut_status} -eq 0 ]] || fail "dry-refs: expected exit 0, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/gone .*state=would-remove .*pushed=verified" "dry-refs"
	assert_contains "${out}" "branch=feat/merged .*state=would-remove .*pushed=verified" "dry-refs"
	assert_not_contains "${out}" "branch=feat/recreated" "dry-refs"
	[[ $(git -C "${repo}" for-each-ref) == "${before}" ]] || fail "dry-refs: the dry run changed a ref" "${out}"

	run_sut "${out}" --root "${root}" --apply
	[[ ${sut_status} -eq 0 ]] || fail "dry-refs: apply: expected exit 0, got ${sut_status}" "${out}"
	assert_branch_absent feat/gone "dry-refs"
	assert_branch_absent feat/merged "dry-refs"
	assert_branch_exists feat/recreated "dry-refs"
	pass
}

# A tracking ref that the fetch would prune is not on the remote any more.
test_dry_run_does_not_trust_a_ref_that_is_gone() {
	local out
	make_fixture drystale
	add_worktree_branch feat/local "${root}/proj/local"
	git -C "${root}/proj/local" commit -q --allow-empty -m "work"
	git -C "${root}/proj/local" push -q origin feat/local:feat/copy
	# A name that runs a command when Bash expands it twice.
	# shellcheck disable=SC2016
	git -C "${root}/proj/local" push -q origin 'feat/local:feat/$(touch${IFS}pwned)'
	delete_on_origin feat/local
	delete_on_origin feat/copy
	# shellcheck disable=SC2016
	delete_on_origin 'feat/$(touch${IFS}pwned)'

	out="${tmpdir}/drystale.out"
	run_sut "${out}" --root "${root}"
	assert_contains "${out}" "branch=feat/local .*state=skipped reason=unpushed" "dry-stale"
	[[ ! -e pwned ]] || fail "dry-stale: a branch name was run as a command"
	run_sut "${out}" --root "${root}" --apply
	assert_contains "${out}" "branch=feat/local .*state=skipped reason=unpushed" "dry-stale"
	pass
}

test_apply_removes_branch_worktree_and_backs_up() {
	local out wt tip
	make_fixture apply
	wt="${root}/proj/feat-alpha"
	add_worktree_branch feat/alpha "${wt}"
	tip="$(git -C "${repo}" rev-parse refs/heads/feat/alpha)"
	delete_on_origin feat/alpha

	out="${tmpdir}/apply.out"
	run_sut "${out}" --root "${root}" --apply

	[[ ${sut_status} -eq 0 ]] || fail "apply: expected exit 0, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/alpha .*state=removed" "apply"
	assert_dir_absent "${wt}" "apply"
	assert_dir_absent "${root}/proj" "apply: empty container should be removed"
	assert_branch_absent feat/alpha "apply"
	assert_backup_ref feat/alpha "${tip}" "apply"
	pass
}

test_protects_master_branch() {
	local out
	make_fixture protected
	git -C "${repo}" branch master
	git -C "${repo}" push -q -u origin master
	delete_on_origin master

	out="${tmpdir}/protected.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply

	assert_branch_exists master "protected"
	assert_contains "${out}" "branch=master .*state=skipped .*reason=protected" "protected"
	pass
}

test_protects_branch_checked_out_in_primary_worktree() {
	local out
	make_fixture checkedout
	git -C "${repo}" switch -q -c feat/current
	git -C "${repo}" push -q -u origin feat/current
	delete_on_origin feat/current

	out="${tmpdir}/checkedout.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply

	assert_branch_exists feat/current "checked-out"
	assert_contains "${out}" "branch=feat/current .*state=skipped .*reason=checked-out" "checked-out"
	pass
}

test_skips_branch_that_a_worktree_is_rebasing() {
	local out mode wt branch
	make_fixture inuse
	git init -q -b main "${tmpdir}/inuse-source"
	init_repo_config "${tmpdir}/inuse-source"
	git -C "${tmpdir}/inuse-source" commit -q --allow-empty -m "initial submodule"
	git -C "${repo}" -c protocol.file.allow=always submodule add -q "${tmpdir}/inuse-source" sub
	git -C "${repo}" commit -q -m "add submodule"
	git -C "${repo}" push -q origin main
	for wt in here gone; do
		add_worktree_branch "feat/rebase-${wt}" "${root}/proj/${wt}"
		git -C "${root}/proj/${wt}" branch "feat/stacked-${wt}"
		git -C "${root}/proj/${wt}" push -q -u origin "feat/stacked-${wt}"
		git -C "${root}/proj/${wt}" commit -q --allow-empty -m "top"
		git -C "${root}/proj/${wt}" push -q
		git -C "${root}/proj/${wt}" -c protocol.file.allow=always submodule update -q --init
		printf '%s\n' local >>"${root}/proj/${wt}/README.md"
		git -C "${root}/proj/${wt}" -c rebase.autoStash=true -c sequence.editor='sed -i 1ibreak' \
			rebase -q -i --update-refs HEAD~2 2>/dev/null
		delete_on_origin "feat/rebase-${wt}"
		delete_on_origin "feat/stacked-${wt}"
	done
	init_repo_config "${root}/proj/gone/sub"
	git -C "${root}/proj/gone/sub" commit -q --allow-empty -m "only copy"
	rm -r "${root}/proj/gone"
	# A crash can leave an empty state file.
	: >"${repo}/.git/BISECT_START"

	out="${tmpdir}/inuse.out"
	for mode in "" --apply --force; do
		run_sut "${out}" --repo "${repo}" --root "${root}" ${mode:+"${mode}"}
		for wt in here gone; do
			for branch in "feat/rebase-${wt}" "feat/stacked-${wt}"; do
				assert_contains "${out}" "branch=${branch} .*worktree=${root}/proj/${wt} .*state=skipped reason=in-use" "in-use"
				assert_branch_exists "${branch}" "in-use"
			done
		done
		assert_contains "${out}" "missing worktree ${root}/proj/gone: uncommitted changes set aside: [0-9a-f]{40}" "in-use"
		assert_contains "${out}" "unpushed commit in sub: .* only copy" "in-use"
	done
	[[ -z $(git -C "${repo}" for-each-ref refs/prune-backup) ]] || fail "in-use: backup ref for a kept branch" "${out}"
	pass
}

test_removes_branch_that_shares_its_name_with_a_tag() {
	local out
	make_fixture sametag
	git -C "${repo}" branch feat/tagged
	git -C "${repo}" push -q -u origin feat/tagged
	git -C "${repo}" tag feat/tagged
	delete_on_origin feat/tagged

	out="${tmpdir}/sametag.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply
	[[ ${sut_status} -eq 0 ]] || fail "same-tag: expected exit 0, got ${sut_status}" "${out}"
	assert_branch_absent feat/tagged "same-tag"
	pass
}

test_skipped_branches_do_not_query_remotes() {
	local out
	make_fixture noquery
	git -C "${repo}" switch -q -c feat/excluded
	git -C "${repo}" push -q -u origin feat/excluded
	git -C "${repo}" commit -q --allow-empty -m "local work"
	git -C "${repo}" switch -q main
	# Fetching works, but listing pull requests would fail.
	git -C "${repo}" remote add broken "${tmpdir}/missing.git"
	git -C "${repo}" config remote.broken.skipFetchAll true
	delete_on_origin feat/excluded

	out="${tmpdir}/noquery.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --exclude 'feat/*'
	assert_contains "${out}" "branch=feat/excluded .*state=skipped reason=excluded" "no-query"
	assert_not_contains "${out}" "cannot list the pull requests" "no-query"
	pass
}

test_skips_unpushed_commits_without_force() {
	local out wt
	make_fixture unpushed
	wt="${root}/proj/feat-gamma"
	add_worktree_branch feat/gamma "${wt}"
	printf '%s\n' extra >"${wt}/extra.txt"
	git -C "${wt}" add extra.txt
	git -C "${wt}" commit -q -m "unpushed work"
	delete_on_origin feat/gamma

	out="${tmpdir}/unpushed.out"
	run_sut "${out}" --root "${root}" --apply

	[[ ${sut_status} -eq 2 ]] || fail "unpushed: expected exit 2, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/gamma .*state=skipped .*reason=unpushed" "unpushed"

	# The first run pruned the tracking ref, but recorded its commit.
	run_sut "${out}" --root "${root}" --apply
	[[ ${sut_status} -eq 2 ]] || fail "unpushed, second run: expected exit 2, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/gamma .*state=skipped .*reason=unpushed" "unpushed, second run"
	assert_dir_exists "${wt}" "unpushed"
	assert_branch_exists feat/gamma "unpushed"
	pass
}

test_removes_branch_behind_its_upstream() {
	local out wt
	make_fixture behind
	wt="${root}/proj/feat-gamma"
	add_worktree_branch feat/gamma "${wt}"
	git -C "${wt}" commit -q --allow-empty -m "commit on the branch"
	git -C "${wt}" commit -q --allow-empty -m "commit added on the remote"
	git -C "${wt}" push -q origin feat/gamma
	git -C "${wt}" reset -q --hard HEAD^
	delete_on_origin feat/gamma

	# A branch that is gone leaves a record in the way of a new one.
	git -C "${repo}" update-ref refs/prune-upstream/feat HEAD
	out="${tmpdir}/behind.out"
	run_sut "${out}" --root "${root}"
	assert_contains "${out}" "branch=feat/gamma .*state=would-remove .*pushed=verified" "behind"
	run_sut "${out}" --root "${root}" --apply
	[[ ${sut_status} -eq 0 ]] || fail "behind: expected exit 0, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/gamma .*pushed=verified" "behind"
	assert_dir_absent "${wt}" "behind"
	assert_branch_absent feat/gamma "behind"
	[[ -z $(git -C "${repo}" for-each-ref refs/prune-upstream/feat) ]] || fail "behind: the upstream record was left behind"
	pass
}

test_removes_branch_with_pull_request_on_another_remote() {
	local out wt
	make_fixture forkpr
	wt="${root}/proj/feat-gamma"
	add_worktree_branch feat/gamma "${wt}"
	git -C "${wt}" commit -q --allow-empty -m "commit on the branch"
	git -C "${wt}" push -q origin feat/gamma
	git clone -q --bare "${origin}" "${tmpdir}/forkpr-parent.git"
	git -C "${tmpdir}/forkpr-parent.git" update-ref refs/pull/7/head refs/heads/feat/gamma
	git -C "${tmpdir}/forkpr-parent.git" update-ref -d refs/heads/feat/gamma
	git -C "${repo}" remote add parent "${tmpdir}/forkpr-parent.git"
	delete_on_origin feat/gamma
	git -C "${repo}" fetch -q --prune origin

	out="${tmpdir}/forkpr.out"
	run_sut "${out}" --root "${root}" --apply
	[[ ${sut_status} -eq 0 ]] || fail "fork-pr: expected exit 0, got ${sut_status}" "${out}"
	assert_branch_absent feat/gamma "fork-pr"
	pass
}

test_skips_unpushed_commits_after_an_earlier_fetch() {
	local out wt
	make_fixture unpushedfetch
	wt="${root}/proj/feat-gamma"
	add_worktree_branch feat/gamma "${wt}"
	git -C "${origin}" update-ref refs/pull/7/head refs/heads/feat/gamma
	git -C "${wt}" commit -q --allow-empty -m "unpushed work"
	delete_on_origin feat/gamma
	git -C "${repo}" fetch -q --prune origin

	out="${tmpdir}/unpushedfetch.out"
	run_sut "${out}" --root "${root}" --apply
	[[ ${sut_status} -eq 2 ]] || fail "unpushed-fetch: expected exit 2, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/gamma .*state=skipped .*reason=unverified" "unpushed-fetch"
	assert_dir_exists "${wt}" "unpushed-fetch"
	assert_branch_exists feat/gamma "unpushed-fetch"
	pass
}

test_force_removes_unpushed_with_backup() {
	local out wt tip
	make_fixture forceunpushed
	wt="${root}/proj/feat-gamma"
	add_worktree_branch feat/gamma "${wt}"
	printf '%s\n' extra >"${wt}/extra.txt"
	git -C "${wt}" add extra.txt
	git -C "${wt}" commit -q -m "unpushed work"
	tip="$(git -C "${repo}" rev-parse refs/heads/feat/gamma)"
	delete_on_origin feat/gamma

	out="${tmpdir}/forceunpushed.out"
	run_sut "${out}" --root "${root}" --force

	[[ ${sut_status} -eq 0 ]] || fail "force-unpushed: expected exit 0, got ${sut_status}" "${out}"
	assert_dir_absent "${wt}" "force-unpushed"
	assert_branch_absent feat/gamma "force-unpushed"
	assert_backup_ref feat/gamma "${tip}" "force-unpushed"
	pass
}

test_skips_dirty_worktree_without_force() {
	local out wt
	make_fixture dirty
	wt="${root}/proj/feat-delta"
	add_worktree_branch feat/delta "${wt}"
	printf '%s\n' modified >"${wt}/README.md"
	delete_on_origin feat/delta

	out="${tmpdir}/dirty.out"
	run_sut "${out}" --root "${root}" --apply

	[[ ${sut_status} -eq 2 ]] || fail "dirty: expected exit 2, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/delta .*state=skipped .*reason=dirty" "dirty"
	assert_dir_exists "${wt}" "dirty"
	assert_branch_exists feat/delta "dirty"
	pass
}

test_force_stashes_dirty_and_removes() {
	local out wt
	make_fixture forcedirty
	wt="${root}/proj/feat-delta"
	add_worktree_branch feat/delta "${wt}"
	printf '%s\n' modified >"${wt}/README.md"
	printf '%s\n' untracked >"${wt}/scratch.txt"
	delete_on_origin feat/delta

	out="${tmpdir}/forcedirty.out"
	run_sut "${out}" --root "${root}" --force

	[[ ${sut_status} -eq 0 ]] || fail "force-dirty: expected exit 0, got ${sut_status}" "${out}"
	assert_dir_absent "${wt}" "force-dirty"
	assert_branch_absent feat/delta "force-dirty"
	git -C "${repo}" stash list | grep -q "prune-stale-worktrees: feat/delta" ||
		fail "force-dirty: no stash entry preserving dirty state" "${out}"
	pass
}

test_flake_lock_only_drift_is_discarded_in_safe_apply() {
	local out wt
	make_fixture flakelock
	wt="${root}/proj/feat-epsilon"
	add_worktree_branch feat/epsilon "${wt}"
	printf '%s\n' '{"nodes":{"drift":true}}' >"${wt}/flake.lock"
	delete_on_origin feat/epsilon

	out="${tmpdir}/flakelock.out"
	run_sut "${out}" --root "${root}" --apply

	[[ ${sut_status} -eq 0 ]] || fail "flake-lock: expected exit 0, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/epsilon .*state=removed .*flake-lock-drift=discarded" "flake-lock"
	assert_dir_absent "${wt}" "flake-lock"
	assert_branch_absent feat/epsilon "flake-lock"
	pass
}

test_flake_lock_plus_other_dirt_is_skipped() {
	local out wt
	make_fixture flakelockmixed
	wt="${root}/proj/feat-zeta"
	add_worktree_branch feat/zeta "${wt}"
	printf '%s\n' '{"nodes":{"drift":true}}' >"${wt}/flake.lock"
	printf '%s\n' modified >"${wt}/README.md"
	delete_on_origin feat/zeta

	out="${tmpdir}/flakelockmixed.out"
	run_sut "${out}" --root "${root}" --apply

	[[ ${sut_status} -eq 2 ]] || fail "flake-lock-mixed: expected exit 2, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/zeta .*state=skipped .*reason=dirty" "flake-lock-mixed"
	assert_dir_exists "${wt}" "flake-lock-mixed"
	assert_branch_exists feat/zeta "flake-lock-mixed"
	pass
}

test_gone_branch_without_worktree_is_deleted() {
	local out tip
	make_fixture branchonly
	git -C "${repo}" branch feat/eta
	git -C "${repo}" push -q -u origin feat/eta
	tip="$(git -C "${repo}" rev-parse refs/heads/feat/eta)"
	delete_on_origin feat/eta

	out="${tmpdir}/branchonly.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply

	[[ ${sut_status} -eq 0 ]] || fail "branch-only: expected exit 0, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/eta .*worktree=none .*state=removed" "branch-only"
	assert_branch_absent feat/eta "branch-only"
	assert_backup_ref feat/eta "${tip}" "branch-only"
	pass
}

test_missing_worktree_directories_do_not_stop_the_run() {
	local out branch
	make_fixture missingdir
	add_worktree_branch feat/dir-gone "${root}/proj/dir-gone"
	add_worktree_branch feat/parent-gone "${root}/other/parent-gone"
	rm -r "${root}/proj/dir-gone" "${root}/other"
	delete_on_origin feat/dir-gone
	delete_on_origin feat/parent-gone

	out="${tmpdir}/missingdir.out"
	run_sut "${out}" --repo "${repo}" --root "${root}"
	[[ ${sut_status} -eq 0 ]] || fail "missing-dir: dry run: expected exit 0, got ${sut_status}" "${out}"
	for branch in feat/dir-gone feat/parent-gone; do
		assert_contains "${out}" "branch=${branch} .*worktree=missing .*state=would-remove" "missing-dir"
	done

	run_sut "${out}" --repo "${repo}" --root "${root}" --apply
	[[ ${sut_status} -eq 0 ]] || fail "missing-dir: expected exit 0, got ${sut_status}" "${out}"
	for branch in feat/dir-gone feat/parent-gone; do
		assert_contains "${out}" "branch=${branch} .*state=removed" "missing-dir"
		assert_branch_absent "${branch}" "missing-dir"
	done
	[[ ! -e "${root}/proj" ]] || fail "missing-dir: empty container left behind" "${out}"
	pass
}

test_missing_worktree_below_a_moved_root_is_removed() {
	local out
	make_fixture movedroot
	add_worktree_branch feat/moved "${root}/other/moved"
	rm -r "${root}/other"
	mv "${root}" "${root}-new"
	ln -s "${root}-new" "${root}"
	delete_on_origin feat/moved

	out="${tmpdir}/movedroot.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply
	[[ ${sut_status} -eq 0 ]] || fail "moved-root: expected exit 0, got ${sut_status}" "${out}"
	assert_branch_absent feat/moved "moved-root"
	pass
}

test_moved_worktree_is_kept() {
	local out
	make_fixture movedwt
	add_worktree_branch feat/moved-wt "${root}/proj/old-place"
	mv "${root}/proj/old-place" "${root}/proj/new-place"
	delete_on_origin feat/moved-wt

	out="${tmpdir}/movedwt.out"
	run_sut "${out}" --root "${root}" --force
	[[ ${sut_status} -eq 2 ]] || fail "moved-wt: expected exit 2, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/moved-wt .*state=skipped reason=moved" "moved-wt"
	assert_branch_exists feat/moved-wt "moved-wt"
	git -C "${root}/proj/new-place" status >/dev/null || fail "moved-wt: the worktree is broken" "${out}"
	pass
}

test_missing_detached_worktrees() {
	local out name kept=(unpushed amended staged rebasing rebasing2 picking locked moved) gone=(clean pushed left)
	make_fixture detached
	for name in "${kept[@]}" "${gone[@]}" present; do
		git -C "${repo}" worktree add -q --detach "${root}/proj/${name}"
	done
	git -C "${repo}" worktree add -q --detach "${tmpdir}/detached-outside/wt"
	git -C "${root}/proj/unpushed" commit -q --allow-empty -m "only here"
	git -C "${root}/proj/amended" commit -q --allow-empty -m "moved away from"
	git -C "${root}/proj/amended" reset -q --hard HEAD^
	printf '%s\n' staged >"${root}/proj/staged/new.txt"
	git -C "${root}/proj/staged" add new.txt
	for name in rebasing rebasing2; do
		git -C "${root}/proj/${name}" -c sequence.editor='sed -i 1ibreak' rebase -q -i HEAD --onto HEAD >/dev/null 2>&1
	done
	git -C "${root}/proj/picking" cherry-pick HEAD >/dev/null 2>&1 || true
	git -C "${repo}" worktree lock "${root}/proj/locked"
	# Only a pull request still has this commit.
	git -C "${root}/proj/pushed" commit -q --allow-empty -m "in a pull request"
	git -C "${root}/proj/pushed" push -q origin HEAD:refs/pull/7/head
	git -C "${root}/proj/left" commit -q --allow-empty -m "also in a pull request"
	git -C "${root}/proj/left" push -q origin HEAD:refs/pull/8/head
	git -C "${root}/proj/left" reset -q --hard HEAD^
	for name in "${kept[@]}" "${gone[@]}"; do
		[[ ${name} == moved ]] || rm -r "${root}/proj/${name:?}"
	done
	mv "${root}/proj/moved" "${root}/proj/new-place"
	rm -r "${tmpdir}/detached-outside"

	out="${tmpdir}/detached.out"
	run_sut "${out}" --repo "${repo}" --root "${root}"
	[[ ${sut_status} -eq 0 ]] || fail "detached: dry run: expected exit 0, got ${sut_status}" "${out}"
	for name in "${gone[@]}"; do
		assert_contains "${out}" "worktree=${root}/proj/${name} state=would-remove" "detached"
		[[ -d ${repo}/.git/worktrees/${name} ]] || fail "detached: the dry run unregistered ${name}" "${out}"
	done

	run_sut "${out}" --repo "${repo}" --root "${root}" --include 'feat/*' --apply
	assert_not_contains "${out}" "detached\\)" "detached: --include"

	run_sut "${out}" --repo "${repo}" --root "${root}" --force
	[[ ${sut_status} -eq 2 ]] || fail "detached: expected exit 2, got ${sut_status}" "${out}"
	for name in "${gone[@]}"; do
		assert_contains "${out}" "worktree=${root}/proj/${name} state=removed" "detached"
		[[ ! -d ${repo}/.git/worktrees/${name} ]] || fail "detached: ${name} is still registered" "${out}"
	done
	for name in "${kept[@]}" present wt; do
		[[ -d ${repo}/.git/worktrees/${name} ]] || fail "detached: ${name} was unregistered" "${out}"
	done
	for name in unpushed amended staged; do
		assert_contains "${out}" "worktree=${root}/proj/${name} state=skipped reason=unsaved" "detached"
	done
	for name in rebasing rebasing2 picking; do
		assert_contains "${out}" "worktree=${root}/proj/${name} state=skipped reason=in-use" "detached"
	done
	assert_contains "${out}" "commits on no branch: .* only here" "detached"
	assert_contains "${out}" "commits on no branch: .* moved away from" "detached"
	assert_contains "${out}" "staged changes: new.txt" "detached"
	assert_dir_exists "${root}/proj/present" "detached"

	"${SUT}" --repo "${repo}" --root "${root}" --json >"${out}" 2>/dev/null
	jq -e '[.repos[].branches[] | select(.branch == null)] | length == 6' <"${out}" >/dev/null ||
		fail "detached: JSON" "${out}"
	pass
}

# merge_with_autostash <worktree>
merge_with_autostash() {
	printf '%s\n' secret >>"$1/README.md"
	git -C "$1" merge -q --no-ff --no-commit --autostash \
		"$(git -C "$1" commit-tree -p HEAD -m side 'HEAD^{tree}')" >/dev/null 2>&1
}

test_missing_worktree_with_unpushed_submodule_history_is_kept() {
	local out wt source sub kind mode sub_git
	source="${tmpdir}/missingsub-source"
	git init -q -b main "${source}"
	init_repo_config "${source}"
	printf '%s\n' root >"${source}/README.md"
	git -C "${source}" add README.md
	git -C "${source}" commit -q -m "initial submodule"
	# A tag of the remote on none of its branches.
	git -C "${source}" checkout -q --detach
	git -C "${source}" commit -q --allow-empty -m "release"
	git -C "${source}" tag release
	git -C "${source}" checkout -q main
	make_fixture missingsub
	git -C "${repo}" -c protocol.file.allow=always submodule add -q "${source}" deps/sub
	# Git names the submodule's repository after its path.
	git -C "${repo}" -c protocol.file.allow=always submodule add -q "${source}" objects
	git -C "${repo}" commit -q -m "add submodule"
	git -C "${repo}" push -q origin main

	for kind in commit left-commit tagged named-objects unborn stash expired-stash broken-stash archived unreadable no-reflog merge-autostash sub-autostash staged sub-staged new-lock staged-lock intent-to-add pushed; do
		wt="${root}/proj/feat-sub-${kind}"
		add_worktree_branch "feat/sub-${kind}" "${wt}"
		git -C "${wt}" -c protocol.file.allow=always submodule update -q --init
		sub="${wt}/deps/sub"
		[[ ${kind} != named-objects ]] || sub="${wt}/objects"
		init_repo_config "${sub}"
		sub_git="$(git -C "${sub}" rev-parse --absolute-git-dir)"
		case "${kind}" in
		commit | left-commit | tagged | named-objects | unborn)
			git -C "${sub}" commit -q --allow-empty -m "only copy"
			[[ ${kind} != left-commit ]] || git -C "${sub}" checkout -q origin/main
			if [[ ${kind} == tagged ]]; then
				git -C "${sub}" tag only-copy
				git -C "${sub}" checkout -q origin/main
				git -C "${sub}" reflog expire --expire=now --all
			fi
			[[ ${kind} != unborn ]] || git -C "${sub}" checkout -q --orphan scratch
			;;
		no-reflog)
			git -C "${sub}" commit -q --allow-empty -m "only copy"
			git -C "${sub}" checkout -q origin/main
			# Unreadable for root too.
			rm "${sub_git}/logs/HEAD"
			mkdir "${sub_git}/logs/HEAD"
			;;
		stash | expired-stash | broken-stash | archived)
			printf '%s\n' secret >"${sub}/file"
			git -C "${sub}" stash push -q --include-untracked -m "only copy"
			[[ ${kind} != expired-stash ]] || git -C "${sub}" reflog expire --expire=now refs/stash
			# A crash can leave an empty file.
			[[ ${kind} != broken-stash ]] || : >"${sub_git}/refs/stash"
			if [[ ${kind} == archived ]]; then
				# The ref that prune-old-stashes keeps.
				git -C "${sub}" update-ref refs/stash-archive/20260101/only-copy 'stash@{0}'
				git -C "${sub}" stash drop -q
			fi
			;;
		unreadable)
			printf '%s\n' 0123456789012345678901234567890123456789 >"${sub_git}/HEAD"
			;;
		merge-autostash)
			merge_with_autostash "${wt}"
			;;
		sub-autostash)
			merge_with_autostash "${sub}"
			;;
		staged)
			printf '%s\n' only-copy >"${wt}/new file"
			git -C "${wt}" add "new file"
			;;
		sub-staged)
			printf '%s\n' only-copy >"${sub}/file"
			git -C "${sub}" add file
			;;
		new-lock)
			# The branch has no flake.lock, so the staged one is no drift.
			git -C "${wt}" rm -q flake.lock
			git -C "${wt}" commit -q -m "remove lock"
			git -C "${wt}" push -q
			printf '%s\n' only-copy >"${wt}/flake.lock"
			git -C "${wt}" add flake.lock
			;;
		intent-to-add)
			printf '%s\n' lost >"${wt}/file"
			git -C "${wt}" add -N file
			;;
		staged-lock)
			printf '%s\n' '{}' >"${wt}/flake.lock"
			git -C "${wt}" add flake.lock
			;;
		esac
		delete_on_origin "feat/sub-${kind}"
		rm -r "${wt}"
	done

	out="${tmpdir}/missingsub.out"
	for mode in --root --apply --force; do
		if [[ ${mode} == --root ]]; then
			run_sut "${out}" --root "${root}" --repo "${repo}"
		else
			run_sut "${out}" --root "${root}" --repo "${repo}" "${mode}"
			[[ ${sut_status} -eq 2 ]] || fail "missing-sub: expected exit 2, got ${sut_status}" "${out}"
		fi
		for kind in commit left-commit tagged named-objects unborn stash expired-stash broken-stash archived unreadable no-reflog merge-autostash sub-autostash staged sub-staged new-lock; do
			assert_contains "${out}" "branch=feat/sub-${kind} .*state=skipped reason=unpushed-submodule" "missing-sub ${mode}"
			assert_branch_exists "feat/sub-${kind}" "missing-sub ${mode}"
		done
		[[ $(find "${repo}/.git/worktrees" -path '*/modules/deps/sub/HEAD' -type f | wc -l) -ge 10 ]] ||
			fail "missing-sub ${mode}: submodule repository deleted" "${out}"
		[[ $(grep -c "stash in deps/sub: " "${out}") -eq 2 ]] ||
			fail "missing-sub ${mode}: expected one line for each stash" "${out}"
		assert_contains "${out}" "unreadable history in .*/modules/deps/sub" "missing-sub ${mode}"
		assert_contains "${out}" "feat-sub-merge-autostash: uncommitted changes set aside: [0-9a-f]{40}" "missing-sub ${mode}"
		assert_contains "${out}" "feat-sub-sub-autostash: uncommitted changes set aside in deps/sub: [0-9a-f]{40}" "missing-sub ${mode}"
		assert_contains "${out}" "feat-sub-staged: staged changes: new file" "missing-sub ${mode}"
		assert_contains "${out}" "feat-sub-new-lock: staged changes: flake.lock" "missing-sub ${mode}"
		assert_contains "${out}" "feat-sub-sub-staged: staged changes in deps/sub: file" "missing-sub ${mode}"
	done
	assert_branch_absent feat/sub-pushed "missing-sub"
	assert_branch_absent feat/sub-staged-lock "missing-sub"
	assert_branch_absent feat/sub-intent-to-add "missing-sub"
	pass
}

test_fetch_does_not_unregister_missing_worktrees() {
	local out
	make_fixture autogc
	add_worktree_branch feat/gone-dir "${root}/proj/gone-dir"
	rm -r "${root}/proj/gone-dir"
	git -C "${repo}" repack -q -d
	git -C "${repo}" commit -q --allow-empty -m "second pack"
	git -C "${repo}" repack -q -d
	# Any fetch now prunes missing worktrees at once, in Git's old and new
	# maintenance strategies. Last, because a commit would do the same.
	git -C "${repo}" config gc.autoPackLimit 1
	git -C "${repo}" config maintenance.autoDetach false
	git -C "${repo}" config gc.worktreePruneExpire now
	[[ -d ${repo}/.git/worktrees/gone-dir ]] || fail "autogc: unregistered before the run"

	out="${tmpdir}/autogc.out"
	run_sut "${out}" --repo "${repo}" --root "${root}"
	assert_contains "${out}" "repo=.* fetch=ok" "autogc"
	[[ -d ${repo}/.git/worktrees/gone-dir ]] || fail "autogc: fetch unregistered the worktree" "${out}"
	pass
}

test_apply_skips_the_worktrees_that_the_dry_run_skips() {
	local out mode
	make_fixture sameskips
	add_worktree_branch feat/outside-gone "${tmpdir}/outside/outside-gone"
	add_worktree_branch feat/lost-gitfile "${root}/proj/lost-gitfile"
	rm -r "${tmpdir}/outside"
	rm "${root}/proj/lost-gitfile/.git"
	delete_on_origin feat/outside-gone
	delete_on_origin feat/lost-gitfile

	out="${tmpdir}/sameskips.out"
	for mode in "" --apply --apply; do
		run_sut "${out}" --repo "${repo}" --root "${root}" ${mode:+"${mode}"}
		assert_contains "${out}" "branch=feat/outside-gone .*state=skipped reason=outside-roots" "same-skips"
		assert_contains "${out}" "branch=feat/lost-gitfile .*state=skipped reason=dirty" "same-skips"
	done
	assert_branch_exists feat/outside-gone "same-skips"
	assert_branch_exists feat/lost-gitfile "same-skips"
	pass
}

test_still_remote_and_no_upstream_branches_untouched() {
	local out
	make_fixture untouched
	git -C "${repo}" branch feat/alive
	git -C "${repo}" push -q -u origin feat/alive
	git -C "${repo}" branch feat/local-only

	out="${tmpdir}/untouched.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply

	[[ ${sut_status} -eq 0 ]] || fail "untouched: expected exit 0, got ${sut_status}" "${out}"
	assert_branch_exists feat/alive "untouched"
	assert_branch_exists feat/local-only "untouched"
	# main + feat/alive track a live upstream; feat/local-only has none.
	assert_contains "${out}" "summary .*still-remote=2 no-upstream=1" "untouched"
	assert_not_contains "${out}" "branch=feat/alive .*state=(removed|would-remove|skipped)" "untouched"
	assert_not_contains "${out}" "branch=feat/local-only .*state=(removed|would-remove|skipped)" "untouched"
	pass
}

test_already_gone_upstream_removed_when_a_pull_request_has_the_tip() {
	local out wt tip
	make_fixture alreadygone
	wt="${root}/proj/feat-theta"
	add_worktree_branch feat/theta "${wt}"
	git -C "${wt}" commit -q --allow-empty -m "pushed work"
	git -C "${wt}" push -q
	tip="$(git -C "${repo}" rev-parse refs/heads/feat/theta)"
	git -C "${origin}" update-ref refs/pull/7/head "${tip}"
	delete_on_origin feat/theta
	git -C "${repo}" fetch -q --prune origin

	out="${tmpdir}/alreadygone.out"
	run_sut "${out}" --root "${root}" --apply

	[[ ${sut_status} -eq 0 ]] || fail "already-gone: expected exit 0, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/theta .*state=removed .*pushed=verified" "already-gone"
	assert_dir_absent "${wt}" "already-gone"
	assert_branch_absent feat/theta "already-gone"
	assert_backup_ref feat/theta "${tip}" "already-gone"
	pass
}

test_helper_is_final_arbiter_for_ignored_state() {
	local out wt
	make_fixture ignoredstate
	wt="${root}/proj/feat-iota"
	printf '%s\n' '*.key' >"${repo}/.gitignore"
	git -C "${repo}" add .gitignore
	git -C "${repo}" commit -q -m "ignore key files"
	git -C "${repo}" push -q origin main
	add_worktree_branch feat/iota "${wt}"
	printf '%s\n' secret >"${wt}/local.key"
	delete_on_origin feat/iota

	out="${tmpdir}/ignoredstate.out"
	run_sut "${out}" --root "${root}" --apply

	[[ ${sut_status} -eq 2 ]] || fail "ignored-state: expected exit 2, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/iota .*state=skipped .*reason=helper-refused" "ignored-state"
	assert_dir_exists "${wt}" "ignored-state"
	assert_branch_exists feat/iota "ignored-state"
	pass
}

test_multiple_roots_are_scanned() {
	local out wt1 repo1 root1 wt2
	make_fixture multiroot1
	repo1="${repo}"
	root1="${root}"
	wt1="${root1}/proj/feat-kappa"
	add_worktree_branch feat/kappa "${wt1}"
	delete_on_origin feat/kappa

	make_fixture multiroot2
	wt2="${root}/proj/feat-lambda"
	add_worktree_branch feat/lambda "${wt2}"
	delete_on_origin feat/lambda

	out="${tmpdir}/multiroot.out"
	run_sut "${out}" --root "${root1}" --root "${root}" --apply

	[[ ${sut_status} -eq 0 ]] || fail "multi-root: expected exit 0, got ${sut_status}" "${out}"
	assert_dir_absent "${wt1}" "multi-root"
	assert_dir_absent "${wt2}" "multi-root"
	git -C "${repo1}" show-ref --verify --quiet refs/heads/feat/kappa &&
		fail "multi-root: feat/kappa still exists" "${out}"
	assert_branch_absent feat/lambda "multi-root"
	pass
}

test_orphan_directories_reported_not_deleted() {
	local out wt orphan_plain orphan_broken
	make_fixture orphans
	wt="${root}/proj/feat-mu"
	add_worktree_branch feat/mu "${wt}"
	orphan_plain="${root}/proj/not-a-worktree"
	mkdir -p "${orphan_plain}"
	printf '%s\n' data >"${orphan_plain}/file.txt"
	orphan_broken="${root}/proj/broken-gitdir"
	mkdir -p "${orphan_broken}"
	printf 'gitdir: %s\n' "${tmpdir}/nonexistent/.git/worktrees/broken" >"${orphan_broken}/.git"

	out="${tmpdir}/orphans.out"
	run_sut "${out}" --root "${root}" --apply

	assert_contains "${out}" "orphan=${orphan_plain}" "orphans"
	assert_contains "${out}" "orphan=${orphan_broken}" "orphans"
	assert_dir_exists "${orphan_plain}" "orphans"
	assert_dir_exists "${orphan_broken}" "orphans"
	pass
}

test_backup_refs_expire_after_retention() {
	local out old_epoch head_sha
	make_fixture expiry
	head_sha="$(git -C "${repo}" rev-parse HEAD)"
	old_epoch=$(($(date +%s) - 90 * 24 * 3600))
	git -C "${repo}" update-ref "refs/prune-backup/feat/old/${old_epoch}" "${head_sha}"
	git -C "${repo}" update-ref "refs/prune-backup/feat/fresh/$(date +%s)" "${head_sha}"

	out="${tmpdir}/expiry.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply --backup-retention-days 30

	if git -C "${repo}" show-ref --verify --quiet "refs/prune-backup/feat/old/${old_epoch}"; then
		fail "expiry: expired backup ref survived" "${out}"
	fi
	[[ -n "$(git -C "${repo}" for-each-ref "refs/prune-backup/feat/fresh")" ]] ||
		fail "expiry: fresh backup ref was expired" "${out}"
	pass
}

test_backup_failure_blocks_branch_deletion() {
	local out head_sha
	make_fixture backupfail
	git -C "${repo}" branch feat/rho
	git -C "${repo}" push -q -u origin feat/rho
	delete_on_origin feat/rho
	# A ref at the exact directory prefix makes refs/prune-backup/feat/rho/<epoch>
	# unwritable, forcing the backup step to fail.
	head_sha="$(git -C "${repo}" rev-parse HEAD)"
	git -C "${repo}" update-ref refs/prune-backup/feat/rho "${head_sha}"

	out="${tmpdir}/backupfail.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply

	[[ ${sut_status} -eq 2 ]] || fail "backup-fail: expected exit 2, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=feat/rho .*state=skipped .*reason=branch-delete-failed" "backup-fail"
	assert_branch_exists feat/rho "backup-fail"
	pass
}

test_fetch_failure_skips_repo() {
	local out wt
	make_fixture fetchfail
	wt="${root}/proj/feat-nu"
	add_worktree_branch feat/nu "${wt}"
	delete_on_origin feat/nu
	git -C "${repo}" remote set-url origin "${tmpdir}/no-such-origin.git"

	out="${tmpdir}/fetchfail.out"
	run_sut "${out}" --root "${root}" --apply

	[[ ${sut_status} -eq 2 ]] || fail "fetch-fail: expected exit 2, got ${sut_status}" "${out}"
	assert_contains "${out}" "repo=${repo} fetch=failed" "fetch-fail"
	assert_dir_exists "${wt}" "fetch-fail"
	assert_branch_exists feat/nu "fetch-fail"
	pass
}

test_exclude_pattern_limits_candidates() {
	local out wt1 wt2
	make_fixture patterns
	wt1="${root}/proj/feat-xi"
	wt2="${root}/proj/fix-omicron"
	add_worktree_branch feat/xi "${wt1}"
	add_worktree_branch fix/omicron "${wt2}"
	delete_on_origin feat/xi
	delete_on_origin fix/omicron

	out="${tmpdir}/patterns.out"
	run_sut "${out}" --root "${root}" --apply --exclude 'feat/*'

	assert_branch_exists feat/xi "patterns"
	assert_dir_exists "${wt1}" "patterns"
	assert_branch_absent fix/omicron "patterns"
	assert_dir_absent "${wt2}" "patterns"
	pass
}

test_include_pattern_limits_candidates() {
	local out wt1 wt2
	make_fixture include
	wt1="${root}/proj/feat-rho"
	wt2="${root}/proj/chore-sigma"
	add_worktree_branch feat/rho "${wt1}"
	add_worktree_branch chore/sigma "${wt2}"
	delete_on_origin feat/rho
	delete_on_origin chore/sigma

	out="${tmpdir}/include.out"
	run_sut "${out}" --root "${root}" --apply --include 'feat/*'

	# Only the included branch is pruned; the non-matching gone branch stays.
	assert_branch_absent feat/rho "include"
	assert_dir_absent "${wt1}" "include"
	assert_branch_exists chore/sigma "include"
	assert_dir_exists "${wt2}" "include"
	pass
}

# Prunes merged branches as of 8 days from now, so that the fixture is idle.
run_sut_merged() {
	local out fake
	out="$1"
	shift
	fake="${tmpdir}/later-bin"
	mkdir -p "${fake}"
	printf '#!/bin/sh\nif [ "$*" = +%%s ]; then echo %s; else exec %s "$@"; fi\n' \
		"$(($(date +%s) + 8 * 86400))" "$(command -v date)" >"${fake}/date"
	chmod +x "${fake}/date"
	PATH="${fake}:${PATH}" run_sut "${out}" --repo "${repo}" --root "${root}" --merged-after-days 7 "$@"
}

test_merged_branches_without_upstream_are_removed() {
	local out equivalent
	make_fixture landed
	add_worktree_branch cc/merged "${root}/proj/merged" nopush
	git -C "${repo}" branch -q --track cc/tracks-main origin/main
	git -C "${repo}" branch -q cc/no-worktree
	add_worktree_branch cc/equivalent "${root}/proj/equivalent" nopush
	printf '%s\n' fix >"${root}/proj/equivalent/fix.txt"
	git -C "${root}/proj/equivalent" add fix.txt
	git -C "${root}/proj/equivalent" commit -q -m "fix"
	equivalent="$(git -C "${repo}" rev-parse cc/equivalent)"
	git -C "${repo}" commit -q --allow-empty -m "other work"
	git -C "${repo}" cherry-pick cc/equivalent >/dev/null
	git -C "${repo}" push -q origin main

	out="${tmpdir}/landed.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply
	assert_contains "${out}" "summary .*removed=0 .*no-upstream=3" "merged, option off"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply --merged-after-days 7
	assert_contains "${out}" "summary .*removed=0 .*no-upstream=3" "merged, too new"

	run_sut_merged "${out}"
	assert_contains "${out}" "branch=cc/merged .*state=would-remove pushed=merged" "merged, dry run"
	assert_branch_exists cc/merged "merged, dry run"

	run_sut_merged "${out}" --apply
	[[ ${sut_status} -eq 0 ]] || fail "merged: expected exit 0, got ${sut_status}" "${out}"
	assert_contains "${out}" "branch=cc/equivalent .*state=removed pushed=equivalent" "merged"
	assert_branch_absent cc/merged "merged"
	assert_branch_absent cc/tracks-main "merged"
	assert_branch_absent cc/no-worktree "merged"
	assert_branch_absent cc/equivalent "merged"
	assert_dir_absent "${root}/proj/merged" "merged"
	assert_dir_absent "${root}/proj/equivalent" "merged"
	assert_branch_exists main "merged"
	assert_backup_ref cc/equivalent "${equivalent}" "merged"
	[[ -z $(git -C "${repo}" for-each-ref refs/prune-backup/cc/merged) ]] ||
		fail "merged: backup ref for a tip that main contains" "${out}"
	pass
}

test_branches_that_did_not_land_are_kept() {
	local out branch
	make_fixture notlanded
	add_worktree_branch cc/unmerged "${root}/proj/unmerged" nopush
	printf '%s\n' only-copy >"${root}/proj/unmerged/work.txt"
	git -C "${root}/proj/unmerged" add work.txt
	git -C "${root}/proj/unmerged" commit -q -m "only copy"
	add_worktree_branch cc/dirty "${root}/proj/dirty" nopush
	printf '%s\n' wip >"${root}/proj/dirty/wip.txt"
	git -C "${repo}" branch -q cc/no-reflog
	rm "${repo}/.git/logs/refs/heads/cc/no-reflog"
	add_worktree_branch feat/pushed "${root}/proj/pushed"
	git -C "${repo}" branch -q cc/pushed-without-upstream
	git -C "${repo}" push -q origin cc/pushed-without-upstream

	# Its only patch lands, but the merge commit adds a change of its own.
	add_worktree_branch cc/merge "${root}/proj/merge" nopush
	printf '%s\n' fix >"${root}/proj/merge/fix.txt"
	git -C "${root}/proj/merge" add fix.txt
	git -C "${root}/proj/merge" commit -q -m "fix"
	git -C "${repo}" commit -q --allow-empty -m "other work"
	git -C "${repo}" cherry-pick cc/merge >/dev/null
	git -C "${root}/proj/merge" merge -q --no-commit main
	printf '%s\n' extra >"${root}/proj/merge/extra.txt"
	git -C "${root}/proj/merge" add extra.txt
	git -C "${root}/proj/merge" commit -q -m "merge main"
	git -C "${repo}" push -q origin main

	# The branch is idle, but its worktree is not.
	add_worktree_branch cc/active "${root}/proj/active" nopush
	GIT_COMMITTER_DATE="$(($(date +%s) + 7 * 86400)) +0000" git -C "${root}/proj/active" checkout -q --detach
	GIT_COMMITTER_DATE="$(($(date +%s) + 7 * 86400)) +0000" git -C "${root}/proj/active" checkout -q cc/active

	out="${tmpdir}/notlanded.out"
	run_sut_merged "${out}" --apply
	assert_contains "${out}" "branch=cc/dirty .*state=skipped reason=dirty" "not landed"
	for branch in cc/unmerged cc/dirty cc/no-reflog cc/merge cc/active feat/pushed \
		cc/pushed-without-upstream; do
		assert_branch_exists "${branch}" "not landed"
	done
	assert_contains "${out}" "summary .*removed=0 " "not landed"
	pass
}

test_merged_detached_worktrees() {
	local out name future
	make_fixture detachedmerged
	for name in merged drifted dirty abandoned unmerged active locked; do
		git -C "${repo}" worktree add -q --detach "${root}/proj/${name}"
	done
	printf '%s\n' '{"nodes":{"drift":true}}' >"${root}/proj/drifted/flake.lock"
	printf '%s\n' wip >"${root}/proj/dirty/wip.txt"
	git -C "${root}/proj/abandoned" commit -q --allow-empty -m "only copy"
	git -C "${root}/proj/abandoned" checkout -q --detach main
	git -C "${root}/proj/unmerged" commit -q --allow-empty -m "not in main"
	future="$(($(date +%s) + 7 * 86400)) +0000"
	GIT_COMMITTER_DATE="${future}" git -C "${root}/proj/active" commit -q --allow-empty -m "moves on"
	GIT_COMMITTER_DATE="${future}" git -C "${root}/proj/active" push -q origin HEAD:main
	git -C "${repo}" worktree lock "${root}/proj/locked"

	out="${tmpdir}/detachedmerged.out"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply
	assert_contains "${out}" "summary .*removed=0 .*blocked=0" "detached, option off"
	run_sut "${out}" --repo "${repo}" --root "${root}" --apply --merged-after-days 7
	assert_contains "${out}" "summary .*removed=0 .*blocked=0" "detached, too new"
	run_sut_merged "${out}"
	assert_contains "${out}" "branch=\(detached\) .*worktree=${root}/proj/merged state=would-remove pushed=merged" "detached, dry run"
	assert_contains "${out}" "worktree=${root}/proj/drifted state=would-remove pushed=merged flake-lock-drift=present" "detached, dry run"
	assert_dir_exists "${root}/proj/merged" "detached, dry run"

	run_sut_merged "${out}" --force
	assert_contains "${out}" "worktree=${root}/proj/merged state=removed pushed=merged" "detached"
	assert_contains "${out}" "worktree=${root}/proj/drifted state=removed pushed=merged flake-lock-drift=discarded" "detached"
	assert_contains "${out}" "worktree=${root}/proj/dirty state=skipped reason=dirty" "detached"
	assert_contains "${out}" "worktree=${root}/proj/abandoned state=skipped reason=unsaved" "detached"
	assert_contains "${out}" "keeping worktree ${root}/proj/abandoned: .* only copy" "detached"
	assert_contains "${out}" "summary .*removed=2 .*blocked=2" "detached"
	assert_dir_absent "${root}/proj/merged" "detached"
	assert_dir_absent "${root}/proj/drifted" "detached"
	for name in dirty abandoned unmerged active locked; do
		assert_dir_exists "${root}/proj/${name}" "detached"
	done
	pass
}

test_json_output_is_valid() {
	local out wt
	make_fixture json
	wt="${root}/proj/feat-pi"
	add_worktree_branch feat/pi "${wt}"
	delete_on_origin feat/pi

	out="${tmpdir}/json.out"
	run_sut "${out}" --root "${root}" --json

	[[ ${sut_status} -eq 0 ]] || fail "json: expected exit 0, got ${sut_status}" "${out}"
	jq -e '.mode == "dry-run"' <"${out}" >/dev/null || fail "json: missing mode" "${out}"
	jq -e '[.repos[].branches[] | select(.branch == "feat/pi" and .state == "would-remove")] | length == 1' \
		<"${out}" >/dev/null || fail "json: candidate entry missing" "${out}"
	assert_dir_exists "${wt}" "json"
	pass
}

test_dry_run_reports_and_preserves
test_dry_run_changes_no_ref
test_dry_run_does_not_trust_a_ref_that_is_gone
test_apply_removes_branch_worktree_and_backs_up
test_protects_master_branch
test_protects_branch_checked_out_in_primary_worktree
test_skips_branch_that_a_worktree_is_rebasing
test_removes_branch_that_shares_its_name_with_a_tag
test_skipped_branches_do_not_query_remotes
test_skips_unpushed_commits_without_force
test_removes_branch_behind_its_upstream
test_removes_branch_with_pull_request_on_another_remote
test_skips_unpushed_commits_after_an_earlier_fetch
test_force_removes_unpushed_with_backup
test_skips_dirty_worktree_without_force
test_force_stashes_dirty_and_removes
test_flake_lock_only_drift_is_discarded_in_safe_apply
test_flake_lock_plus_other_dirt_is_skipped
test_gone_branch_without_worktree_is_deleted
test_missing_worktree_directories_do_not_stop_the_run
test_missing_worktree_below_a_moved_root_is_removed
test_moved_worktree_is_kept
test_missing_detached_worktrees
test_missing_worktree_with_unpushed_submodule_history_is_kept
test_fetch_does_not_unregister_missing_worktrees
test_apply_skips_the_worktrees_that_the_dry_run_skips
test_still_remote_and_no_upstream_branches_untouched
test_already_gone_upstream_removed_when_a_pull_request_has_the_tip
test_helper_is_final_arbiter_for_ignored_state
test_multiple_roots_are_scanned
test_orphan_directories_reported_not_deleted
test_backup_refs_expire_after_retention
test_backup_failure_blocks_branch_deletion
test_fetch_failure_skips_repo
test_exclude_pattern_limits_candidates
test_include_pattern_limits_candidates
test_merged_branches_without_upstream_are_removed
test_branches_that_did_not_land_are_kept
test_merged_detached_worktrees
test_json_output_is_valid

printf '%d passed\n' "${tests_passed}"
