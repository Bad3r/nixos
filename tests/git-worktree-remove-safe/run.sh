#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="${SCRIPT_DIR}/../../scripts/git-worktree-remove-safe.sh"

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

init_repo() {
	local repo
	repo="$1"

	git init -q "${repo}"
	git -C "${repo}" config user.email tests@example.invalid
	git -C "${repo}" config user.name "git-worktree-remove-safe tests"
}

commit_all() {
	local repo message
	repo="$1"
	message="$2"

	git -C "${repo}" add .
	git -C "${repo}" commit -q -m "${message}"
}

make_submodule_source() {
	local name submodule_source
	name="$1"
	submodule_source="${tmpdir}/${name}-submodule-source"

	mkdir -p "${submodule_source}"
	init_repo "${submodule_source}"
	printf '%s\n' '.pre-commit-config.yaml' >"${submodule_source}/.gitignore"
	printf '%s\n' "submodule ${name}" >"${submodule_source}/README.md"
	commit_all "${submodule_source}" "initial submodule"

	printf '%s\n' "${submodule_source}"
}

add_submodule() {
	local repo submodule_source
	repo="$1"
	submodule_source="$2"

	git -C "${repo}" -c protocol.file.allow=always submodule add -q "${submodule_source}" deps/sub
	commit_all "${repo}" "add submodule"
}

assert_worktree_removed() {
	local repo worktree
	repo="$1"
	worktree="$2"

	if git -C "${repo}" worktree list --porcelain | grep -Fxq "worktree ${worktree}"; then
		printf 'FAIL: worktree is still registered: %s\n' "${worktree}" >&2
		exit 1
	fi
	if [[ -e ${worktree} ]]; then
		printf 'FAIL: worktree path still exists: %s\n' "${worktree}" >&2
		exit 1
	fi
}

assert_worktree_kept() {
	local repo worktree
	repo="$1"
	worktree="$2"

	if ! git -C "${repo}" worktree list --porcelain | grep -Fxq "worktree ${worktree}"; then
		printf 'FAIL: worktree was removed: %s\n' "${worktree}" >&2
		exit 1
	fi
	if [[ ! -d ${worktree} ]]; then
		printf 'FAIL: worktree path is missing: %s\n' "${worktree}" >&2
		exit 1
	fi
}

test_ignored_root_precommit_config_allows_removal() {
	local repo worktree
	repo="${tmpdir}/ignored-root"
	worktree="${tmpdir}/ignored-root-worktree"

	mkdir -p "${repo}"
	init_repo "${repo}"
	printf '%s\n' '.pre-commit-config.yaml' >"${repo}/.gitignore"
	printf '%s\n' root >"${repo}/README.md"
	commit_all "${repo}" "initial root"

	git -C "${repo}" worktree add -q -b ignored-root-test "${worktree}"
	printf '%s\n' generated >"${worktree}/.pre-commit-config.yaml"

	(cd "${repo}" && "${SUT}" "${worktree}")
	assert_worktree_removed "${repo}" "${worktree}"
}

test_tracked_root_precommit_config_refuses_removal_with_submodules() {
	local repo submodule_source worktree stderr_file
	repo="${tmpdir}/tracked-root"
	worktree="${tmpdir}/tracked-root-worktree"
	stderr_file="${tmpdir}/tracked-root.stderr"

	mkdir -p "${repo}"
	init_repo "${repo}"
	printf '%s\n' tracked >"${repo}/.pre-commit-config.yaml"
	printf '%s\n' root >"${repo}/README.md"
	commit_all "${repo}" "initial root"
	submodule_source="$(make_submodule_source tracked-root)"
	add_submodule "${repo}" "${submodule_source}"

	git -C "${repo}" worktree add -q -b tracked-root-test "${worktree}"
	git -C "${worktree}" -c protocol.file.allow=always submodule update -q --init --recursive
	printf '%s\n' modified >"${worktree}/.pre-commit-config.yaml"

	if (cd "${repo}" && "${SUT}" "${worktree}") 2>"${stderr_file}"; then
		printf 'FAIL: tracked .pre-commit-config.yaml did not block removal\n' >&2
		exit 1
	fi
	assert_worktree_kept "${repo}" "${worktree}"
}

test_ignored_submodule_precommit_config_allows_removal() {
	local repo submodule_source worktree
	repo="${tmpdir}/ignored-submodule"
	worktree="${tmpdir}/ignored-submodule-worktree"

	mkdir -p "${repo}"
	init_repo "${repo}"
	printf '%s\n' root >"${repo}/README.md"
	commit_all "${repo}" "initial root"
	submodule_source="$(make_submodule_source ignored-submodule)"
	add_submodule "${repo}" "${submodule_source}"

	git -C "${repo}" worktree add -q -b ignored-submodule-test "${worktree}"
	git -C "${worktree}" -c protocol.file.allow=always submodule update -q --init --recursive
	printf '%s\n' generated >"${worktree}/deps/sub/.pre-commit-config.yaml"

	(cd "${repo}" && "${SUT}" "${worktree}")
	assert_worktree_removed "${repo}" "${worktree}"
}

test_force_removes_dirty_worktree_with_submodules() {
	local repo submodule_source worktree stderr_file
	repo="${tmpdir}/force"
	worktree="${tmpdir}/force-worktree"
	stderr_file="${tmpdir}/force.stderr"

	mkdir -p "${repo}"
	init_repo "${repo}"
	printf '%s\n' root >"${repo}/README.md"
	commit_all "${repo}" "initial root"
	submodule_source="$(make_submodule_source force)"
	add_submodule "${repo}" "${submodule_source}"

	git -C "${repo}" worktree add -q -b force-test "${worktree}"
	git -C "${worktree}" -c protocol.file.allow=always submodule update -q --init --recursive
	printf '%s\n' draft >"${worktree}/draft.txt"
	printf '%s\n' draft >"${worktree}/deps/sub/draft.txt"

	if (cd "${repo}" && "${SUT}" "${worktree}") 2>/dev/null; then
		printf 'FAIL: dirty worktree was removed without --force\n' >&2
		exit 1
	fi
	assert_worktree_kept "${repo}" "${worktree}"

	(cd "${repo}" && "${SUT}" --force "${worktree}") 2>"${stderr_file}"
	assert_worktree_removed "${repo}" "${worktree}"
	for reported in 'draft.txt' 'deps/sub/draft.txt'; do
		if ! grep -Fq -- "${reported}" "${stderr_file}"; then
			printf 'FAIL: --force did not report discarded %s\n' "${reported}" >&2
			exit 1
		fi
	done
}

test_refuses_unpushed_submodule_commits_and_stashes() {
	local repo submodule_source worktree stderr_file sub sub_git kind commit message parent
	repo="${tmpdir}/unpushed"
	worktree="${tmpdir}/unpushed-worktree"
	stderr_file="${tmpdir}/unpushed.stderr"
	sub="${worktree}/deps/sub"

	mkdir -p "${repo}"
	init_repo "${repo}"
	printf '%s\n' root >"${repo}/README.md"
	commit_all "${repo}" "initial root"
	submodule_source="$(make_submodule_source unpushed)"
	# A tag of the remote on none of its branches.
	git -C "${submodule_source}" checkout -q --detach
	git -C "${submodule_source}" commit -q --allow-empty -m "release"
	git -C "${submodule_source}" tag release
	git -C "${submodule_source}" checkout -q -
	add_submodule "${repo}" "${submodule_source}"

	for kind in commit left-commit tag-commit unreadable-reflog-commit unreadable-logs-commit deinit-commit orphan-commit unreadable-commit stash expired-stash archived-stash broken-stash unreadable-tree; do
		git -C "${repo}" worktree add -q -b "unpushed-${kind}" "${worktree}"
		git -C "${worktree}" -c protocol.file.allow=always submodule update -q --init --recursive
		git -C "${sub}" config user.email tests@example.invalid
		git -C "${sub}" config user.name "git-worktree-remove-safe tests"
		sub_git="$(git -C "${sub}" rev-parse --absolute-git-dir)"
		message="commit in deps/sub: .*only copy"
		printf '%s\n' secret >>"${sub}/README.md"
		if [[ ${kind} == unreadable-tree ]]; then
			parent="$(git -C "${sub}" rev-parse HEAD:)"
			rm "${sub_git}/objects/${parent:0:2}/${parent:2}"
			message="unreadable submodule status"
		elif [[ ${kind} != *stash ]]; then
			# A message of its own keeps the hash different from the pushed ones.
			commit_all "${sub}" "only copy, ${kind}"
			commit="$(git -C "${sub}" rev-parse HEAD)"
			commit_all "${worktree}" "bump submodule"
			# A branch switch moves the submodule's detached HEAD to another pin.
			if [[ ${kind} == left-commit || ${kind} == tag-commit || ${kind} == unreadable-reflog-commit || ${kind} == unreadable-logs-commit ]]; then
				git -C "${worktree}" checkout -q HEAD~
				git -C "${worktree}" submodule update -q
				if [[ ${kind} == tag-commit ]]; then
					git -C "${sub}" tag keep "${commit}"
					git -C "${sub}" reflog expire --expire=all --all
				elif [[ ${kind} == unreadable-reflog-commit ]]; then
					# The build user could be root, who reads any file.
					rm "${sub_git}/logs/HEAD"
					mkdir "${sub_git}/logs/HEAD"
					message="unreadable history in deps/sub"
				elif [[ ${kind} == unreadable-logs-commit ]]; then
					rm -r "${sub_git}/logs"
					: >"${sub_git}/logs"
					message="unreadable history in deps/sub"
				fi
			elif [[ ${kind} == deinit-commit ]]; then
				git -C "${worktree}" submodule deinit -q deps/sub
			elif [[ ${kind} == orphan-commit ]]; then
				# Back to the committed pin, on a branch without commits.
				git -C "${worktree}" checkout -q HEAD~
				git -C "${worktree}" submodule update -q
				git -C "${sub}" symbolic-ref HEAD refs/heads/orphan
				message="unreadable history in deps/sub"
			elif [[ ${kind} == unreadable-commit ]]; then
				parent="$(git -C "${sub}" rev-parse HEAD~)"
				rm "${sub_git}/objects/${parent:0:2}/${parent:2}"
				message="unreadable history in deps/sub"
			fi
		else
			git -C "${sub}" stash push -q -m "only copy"
			message="stash in deps/sub: .*only copy"
			if [[ ${kind} == expired-stash ]]; then
				git -C "${sub}" reflog expire --expire=now refs/stash
			elif [[ ${kind} == archived-stash ]]; then
				# The ref that prune-old-stashes keeps.
				git -C "${sub}" update-ref refs/stash-archive/2026-01-01/only-copy 'stash@{0}'
				git -C "${sub}" stash drop -q
				message="unpushed commit in deps/sub: .*only copy"
			elif [[ ${kind} == broken-stash ]]; then
				# A crash can leave an empty file.
				: >"${sub_git}/refs/stash"
				message="unreadable history in deps/sub"
			fi
		fi

		if (cd "${repo}" && "${SUT}" "${worktree}") 2>"${stderr_file}"; then
			printf 'FAIL: removed a submodule with an unpushed %s\n' "${kind}" >&2
			exit 1
		fi
		assert_worktree_kept "${repo}" "${worktree}"
		grep -q "${message}" "${stderr_file}" || {
			printf 'FAIL: the unpushed %s was not named\n' "${kind}" >&2
			exit 1
		}

		if [[ ${kind} == *commit && ${kind} != orphan-commit && ${kind} != unreadable-* ]]; then
			git --git-dir="${sub_git}" --work-tree="${tmpdir}" push -q origin "${commit}:refs/heads/pushed-${kind}"
			# A file named HEAD in the current directory is not taken for a path.
			(cd "${repo}/.git" && "${SUT}" "${worktree}")
		else
			(cd "${repo}" && "${SUT}" --force "${worktree}") 2>/dev/null
		fi
		assert_worktree_removed "${repo}" "${worktree}"
	done
}

test_asks_every_submodule_remote_for_tags() {
	local repo submodule_source fork worktree sub
	repo="${tmpdir}/remotes"
	worktree="${tmpdir}/remotes-worktree"
	sub="${worktree}/deps/sub"

	mkdir -p "${repo}" "${tmpdir}/bin"
	init_repo "${repo}"
	printf '%s\n' root >"${repo}/README.md"
	commit_all "${repo}" "initial root"
	submodule_source="$(make_submodule_source remotes)"
	add_submodule "${repo}" "${submodule_source}"
	fork="${tmpdir}/remotes-fork"
	git clone -q "${submodule_source}" "${fork}"
	git -C "${fork}" config user.email tests@example.invalid
	git -C "${fork}" config user.name "git-worktree-remove-safe tests"
	git -C "${fork}" checkout -q --detach
	git -C "${fork}" commit -q --allow-empty -m "release of the fork"
	git -C "${fork}" tag fork-release

	git -C "${repo}" worktree add -q -b remotes-test "${worktree}"
	git -C "${worktree}" -c protocol.file.allow=always submodule update -q --init
	git -C "${sub}" fetch -q "${fork}" tag fork-release
	# A remote that does not answer, listed before the one with the tag.
	# shellcheck disable=SC2016 # Expanded by the remote helper.
	printf '%s\n' '#!/bin/sh' 'echo "${GIT_ASKPASS-unset}${SSH_ASKPASS_REQUIRE-unset}" >"$2"' 'exit 1' >"${tmpdir}/bin/git-remote-askpass"
	chmod +x "${tmpdir}/bin/git-remote-askpass"
	git -C "${sub}" remote add broken "askpass::${tmpdir}/askpass"
	git -C "${sub}" remote add fork "${fork}"

	(cd "${repo}" && PATH="${tmpdir}/bin:${PATH}" GIT_ASKPASS=dialog "${SUT}" "${worktree}") 2>/dev/null
	assert_worktree_removed "${repo}" "${worktree}"
	[[ $(<"${tmpdir}/askpass") == never ]] || {
		printf 'FAIL: git can ask for a password in a dialog\n' >&2
		exit 1
	}
}

test_refuses_commits_only_on_a_detached_head() {
	local repo worktree stderr_file
	repo="${tmpdir}/detached"
	worktree="${tmpdir}/detached-worktree"
	stderr_file="${tmpdir}/detached.stderr"

	mkdir -p "${repo}"
	init_repo "${repo}"
	printf '%s\n' root >"${repo}/README.md"
	commit_all "${repo}" "initial root"
	git -C "${repo}" worktree add -q --detach "${worktree}"
	printf '%s\n' more >>"${worktree}/README.md"
	commit_all "${worktree}" "only copy"

	if (cd "${repo}" && "${SUT}" "${worktree}") 2>"${stderr_file}"; then
		printf 'FAIL: removed a detached HEAD with a commit on no branch\n' >&2
		exit 1
	fi
	assert_worktree_kept "${repo}" "${worktree}"
	grep -q 'commit on no branch: .*only copy' "${stderr_file}" || {
		printf 'FAIL: the commit on no branch was not named\n' >&2
		exit 1
	}

	git -C "${repo}" branch keep "$(git -C "${worktree}" rev-parse HEAD)"
	(cd "${repo}" && "${SUT}" "${worktree}")
	assert_worktree_removed "${repo}" "${worktree}"
}

test_refuses_changes_that_a_rebase_set_aside() {
	local repo worktree stderr_file stashed
	repo="${tmpdir}/autostash"
	worktree="${tmpdir}/autostash-worktree"
	stderr_file="${tmpdir}/autostash.stderr"

	mkdir -p "${repo}"
	init_repo "${repo}"
	printf '%s\n' root >"${repo}/README.md"
	commit_all "${repo}" "initial root"
	git -C "${repo}" worktree add -q -b autostash-test "${worktree}"
	printf '%s\n' one >"${worktree}/one"
	commit_all "${worktree}" "one"
	printf '%s\n' two >"${worktree}/two"
	commit_all "${worktree}" "two"
	printf '%s\n' changed >"${worktree}/README.md"
	GIT_SEQUENCE_EDITOR='sed -i "1s/^pick/edit/"' git -C "${worktree}" rebase -q -i --autostash HEAD~2 >/dev/null 2>&1
	stashed="$(<"$(git -C "${worktree}" rev-parse --absolute-git-dir)/rebase-merge/autostash")"
	[[ -z $(git -C "${worktree}" status --porcelain) ]]

	if (cd "${repo}" && "${SUT}" "${worktree}") 2>"${stderr_file}"; then
		printf 'FAIL: removed changes that a rebase set aside\n' >&2
		exit 1
	fi
	assert_worktree_kept "${repo}" "${worktree}"
	grep -q "uncommitted changes set aside: ${stashed}" "${stderr_file}" || {
		printf 'FAIL: the changes that a rebase set aside were not named\n' >&2
		exit 1
	}

	(cd "${repo}" && "${SUT}" --force "${worktree}") 2>"${stderr_file}"
	grep -q "uncommitted changes set aside: ${stashed}" "${stderr_file}"
	assert_worktree_removed "${repo}" "${worktree}"
}

test_force_still_refuses_the_primary_worktree() {
	local repo
	repo="${tmpdir}/force-primary"

	mkdir -p "${repo}"
	init_repo "${repo}"
	printf '%s\n' root >"${repo}/README.md"
	commit_all "${repo}" "initial root"

	if (cd "${tmpdir}" && "${SUT}" --force "${repo}") 2>/dev/null; then
		printf 'FAIL: --force removed the primary worktree\n' >&2
		exit 1
	fi
	[[ -d ${repo}/.git ]]
}

test_removes_from_outside_the_owning_repository() {
	local repo other worktree
	repo="${tmpdir}/outside"
	other="${tmpdir}/outside-other"
	worktree="${tmpdir}/outside-worktree"

	for dir in "${repo}" "${other}"; do
		mkdir -p "${dir}"
		init_repo "${dir}"
		printf '%s\n' root >"${dir}/README.md"
		commit_all "${dir}" "initial root"
	done
	git -C "${repo}" worktree add -q -b outside-test "${worktree}"

	(cd "${other}" && "${SUT}" "${worktree}")
	assert_worktree_removed "${repo}" "${worktree}"
}

test_refuses_the_worktree_containing_the_current_directory() {
	local repo worktree
	repo="${tmpdir}/inside"
	worktree="${tmpdir}/inside-worktree"

	mkdir -p "${repo}"
	init_repo "${repo}"
	printf '%s\n' root >"${repo}/README.md"
	commit_all "${repo}" "initial root"
	git -C "${repo}" worktree add -q -b inside-test "${worktree}"
	mkdir "${worktree}/sub"

	if (cd "${worktree}/sub" && "${SUT}" --force "${worktree}") 2>/dev/null; then
		printf 'FAIL: removed the worktree containing the current directory\n' >&2
		exit 1
	fi
	assert_worktree_kept "${repo}" "${worktree}"
}

test_ignored_copies_of_primary_files_allow_removal() {
	local repo worktree change
	repo="${tmpdir}/copies"
	worktree="${tmpdir}/copies-worktree"

	mkdir -p "${repo}"
	init_repo "${repo}"
	printf '%s\n' '.tool/' local.json >"${repo}/.gitignore"
	commit_all "${repo}" "initial root"
	mkdir -p "${repo}/.tool/sub"
	printf '%s\n' shared | tee "${repo}/.tool/sub/a" >"${repo}/local.json"

	for change in "local.json" ".tool/sub/a" ".tool/sub/new" none; do
		git -C "${repo}" worktree add -q -B copies-test "${worktree}"
		cp -r "${repo}/.tool" "${repo}/local.json" "${worktree}"
		printf '%s\n' later >"${repo}/.tool/only-in-primary"
		if [[ ${change} == none ]]; then
			(cd "${repo}" && "${SUT}" "${worktree}")
			assert_worktree_removed "${repo}" "${worktree}"
			continue
		fi
		printf '%s\n' local >"${worktree}/${change}"
		if (cd "${repo}" && "${SUT}" "${worktree}") 2>/dev/null; then
			printf 'FAIL: local content in %s did not block removal\n' "${change}" >&2
			exit 1
		fi
		assert_worktree_kept "${repo}" "${worktree}"
		(cd "${repo}" && "${SUT}" --force "${worktree}") 2>/dev/null
	done
}

test_ignored_root_precommit_config_allows_removal
test_ignored_copies_of_primary_files_allow_removal
test_tracked_root_precommit_config_refuses_removal_with_submodules
test_ignored_submodule_precommit_config_allows_removal
test_force_removes_dirty_worktree_with_submodules
test_refuses_unpushed_submodule_commits_and_stashes
test_asks_every_submodule_remote_for_tags
test_refuses_commits_only_on_a_detached_head
test_refuses_changes_that_a_rebase_set_aside
test_force_still_refuses_the_primary_worktree
test_removes_from_outside_the_owning_repository
test_refuses_the_worktree_containing_the_current_directory

printf '12 passed\n'
