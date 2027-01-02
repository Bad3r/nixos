#!/usr/bin/env bash
# Prunes local branches whose upstream is gone on the remote, together with
# the worktrees backing them. Dry-run by default; --apply performs safe
# deletions; --force additionally handles unpushed commits and dirty
# worktrees after preserving their state (backup ref, stash).
# --merged-after-days also prunes branches that were never pushed and worktrees
# with a detached HEAD, once the default branch has their commits.
#
# Deleted branch tips are preserved under refs/prune-backup/<branch>/<epoch>,
# except those reported as pushed=merged: the default branch contains them.
set -Eeuo pipefail
export LC_ALL=C

prog_name="${0##*/}"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
	# Help requested explicitly (-h/--help) prints to stdout; callers on the
	# error path redirect this to stderr with `usage >&2`.
	cat <<EOF
usage: ${prog_name} [options]

Detects local branches whose upstream tracking branch is gone after
'git fetch --all --prune', then removes the matching worktree under the
scanned roots and deletes the local branch. Also unregisters worktrees with a
detached HEAD whose directory is gone, unless Git holds unsaved work of theirs.
Dry-run unless --apply.

options:
  --apply                     perform safe deletions (default: dry-run)
  --force                     also prune candidates whose commits are not known
                              to be on the remote, or with a dirty worktree;
                              tips are kept as backup refs and dirty state is
                              stashed first (implies --apply)
  --merged-after-days N       also prune branches without a remote branch of their
                              own when the default branch of origin has all their
                              commits, or the same patches, and neither they nor
                              their worktree moved for N days; also remove
                              worktrees with a detached HEAD that the default
                              branch contains, after as long (default: off)
  --root DIR                  worktree root to scan (repeatable,
                              default: \$HOME/trees)
  --repo DIR                  repository to scan even when it has no worktree
                              under the roots (repeatable)
  --include GLOB              only consider branches matching GLOB (repeatable)
  --exclude GLOB              skip branches matching GLOB (repeatable)
  --backup-retention-days N   expire refs/prune-backup/* after N days
                              (default: 90, 0 disables expiry)
  --json                      emit a machine-readable summary on stdout
  -h, --help                  show this help

exit codes:
  0  success (dry-run always exits 0 unless a hard error occurs)
  1  hard error (usage, lock contention, missing helper)
  2  apply mode: a candidate was blocked by a safety check or a repository
     could not be scanned (failed fetch, missing --repo path)
EOF
}

error_msg() {
	printf '%s: %s\n' "${prog_name}" "$1" >&2
}

die() {
	error_msg "$1"
	exit 1
}

mode=dry-run
declare -a roots=()
declare -a extra_repos=()
declare -a include_globs=()
declare -a exclude_globs=()
backup_retention_days=90
merged_after_days=""
json_output=false

while [[ $# -gt 0 ]]; do
	case "$1" in
	--apply)
		if [[ ${mode} == dry-run ]]; then mode=apply; fi
		shift
		;;
	--force)
		mode=force
		shift
		;;
	--root)
		[[ $# -ge 2 ]] || die "--root requires a directory argument"
		roots+=("$2")
		shift 2
		;;
	--repo)
		[[ $# -ge 2 ]] || die "--repo requires a directory argument"
		extra_repos+=("$2")
		shift 2
		;;
	--include)
		[[ $# -ge 2 ]] || die "--include requires a glob argument"
		include_globs+=("$2")
		shift 2
		;;
	--exclude)
		[[ $# -ge 2 ]] || die "--exclude requires a glob argument"
		exclude_globs+=("$2")
		shift 2
		;;
	--backup-retention-days)
		[[ $# -ge 2 && $2 =~ ^[0-9]+$ ]] || die "--backup-retention-days requires a non-negative integer"
		backup_retention_days="$2"
		shift 2
		;;
	--merged-after-days)
		[[ $# -ge 2 && $2 =~ ^[0-9]+$ ]] || die "--merged-after-days requires a non-negative integer"
		merged_after_days="$2"
		shift 2
		;;
	--json)
		json_output=true
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		error_msg "unknown option: $1"
		usage >&2
		exit 1
		;;
	esac
done

# Only fall back to the default root when the caller named neither a root nor
# a specific --repo; an explicit --repo alone means "scan just that repo",
# so pulling in $HOME/trees anyway would be a surprising extra scan.
if [[ ${#roots[@]} -eq 0 && ${#extra_repos[@]} -eq 0 ]]; then
	roots=("${HOME}/trees")
fi

if ${json_output} && ! command -v jq >/dev/null 2>&1; then
	die "--json requires jq on PATH"
fi

find_remove_helper() {
	if [[ -n ${PRUNE_WORKTREE_REMOVE_HELPER:-} ]]; then
		printf '%s\n' "${PRUNE_WORKTREE_REMOVE_HELPER}"
		return 0
	fi
	if [[ -x "${script_dir}/git-worktree-remove-safe.sh" ]]; then
		printf '%s\n' "${script_dir}/git-worktree-remove-safe.sh"
		return 0
	fi
	if command -v git-worktree-remove-safe >/dev/null 2>&1; then
		command -v git-worktree-remove-safe
		return 0
	fi
	return 1
}

remove_helper="$(find_remove_helper)" ||
	die "git-worktree-remove-safe helper not found (set PRUNE_WORKTREE_REMOVE_HELPER)"

lock_dir="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}"
lock_file="${lock_dir}/prune-stale-worktrees.$(id -u).lock"
exec 200>"${lock_file}"
flock -n 200 || die "another instance is already running (lock: ${lock_file})"

now_epoch="$(date +%s)"

# Global counters and record accumulators.
count_removed=0
count_would_remove=0
count_blocked=0
count_orphans=0
count_still_remote=0
count_no_upstream=0
count_backups_expired=0

declare -a repo_records=()
declare -a branch_records=()
declare -a orphan_records=()

log_line() {
	if ! ${json_output}; then
		printf '%s\n' "$1"
	fi
}

record_repo() {
	local path fetch_state
	path="$1"
	fetch_state="$2"
	repo_records+=("${path}"$'\t'"${fetch_state}")
	log_line "repo=${path} fetch=${fetch_state}"
}

# record_branch <repo> <branch> <worktree> <state> <reason> <pushed> <drift>
record_branch() {
	local repo branch worktree state reason pushed drift line
	repo="$1"
	branch="$2"
	worktree="$3"
	state="$4"
	reason="$5"
	pushed="$6"
	drift="$7"
	branch_records+=("${repo}"$'\t'"${branch}"$'\t'"${worktree}"$'\t'"${state}"$'\t'"${reason}"$'\t'"${pushed}"$'\t'"${drift}")
	line="branch=${branch} repo=${repo} worktree=${worktree} state=${state}"
	[[ -n ${reason} ]] && line+=" reason=${reason}"
	[[ -n ${pushed} ]] && line+=" pushed=${pushed}"
	[[ -n ${drift} ]] && line+=" flake-lock-drift=${drift}"
	log_line "${line}"
}

record_orphan() {
	local path reason
	path="$1"
	reason="$2"
	orphan_records+=("${path}"$'\t'"${reason}")
	count_orphans=$((count_orphans + 1))
	log_line "orphan=${path} reason=${reason}"
}

canonical() {
	readlink -f -- "$1"
}

is_under_roots() {
	local path root canon_root
	path="$1"
	for root in "${roots[@]}"; do
		canon_root="$(canonical "${root}" 2>/dev/null)" || continue
		if [[ ${path} == "${canon_root}"/* ]]; then
			return 0
		fi
	done
	return 1
}

branch_matches_filters() {
	local branch glob matched
	branch="$1"
	if [[ ${#include_globs[@]} -gt 0 ]]; then
		matched=false
		for glob in "${include_globs[@]}"; do
			# shellcheck disable=SC2053 # glob matching is intentional
			if [[ ${branch} == ${glob} ]]; then
				matched=true
				break
			fi
		done
		${matched} || return 1
	fi
	for glob in "${exclude_globs[@]}"; do
		# shellcheck disable=SC2053 # glob matching is intentional
		if [[ ${branch} == ${glob} ]]; then
			return 1
		fi
	done
	return 0
}

# Discovery: map worktree directories under the roots to their owning
# repositories (the main worktree that holds the shared .git directory).
declare -A repo_set=()
declare -A found_git_dirs=() # Git directories of the worktrees that the scan found

register_worktree_dir() {
	local dir common_dir git_dir owner
	dir="$1"
	if ! common_dir="$(git -C "${dir}" rev-parse --git-common-dir 2>/dev/null)"; then
		record_orphan "${dir}" broken-gitdir
		return
	fi
	if git_dir="$(git -C "${dir}" rev-parse --absolute-git-dir)"; then
		found_git_dirs["$(canonical "${git_dir}")"]=1
	fi
	if [[ ${common_dir} != /* ]]; then
		common_dir="${dir}/${common_dir}"
	fi
	common_dir="$(canonical "${common_dir}")"
	owner="${common_dir%/*}"
	if [[ ${common_dir##*/} != ".git" ]]; then
		# Bare repository or unusual layout; branch cleanup still works from the
		# git directory itself, worktree removal is guarded per candidate.
		owner="${common_dir}"
	fi
	repo_set["${owner}"]=1
}

scan_roots() {
	local root canon_root level1 level2
	for root in "${roots[@]}"; do
		canon_root="$(canonical "${root}" 2>/dev/null)" || {
			error_msg "root does not exist, skipping: ${root}"
			continue
		}
		for level1 in "${canon_root}"/*/; do
			[[ -d ${level1} ]] || continue
			level1="${level1%/}"
			if [[ -e "${level1}/.git" ]]; then
				register_worktree_dir "${level1}"
				continue
			fi
			# Containers without any worktree are left alone; their nested entries
			# are each registered or reported as orphans below.
			for level2 in "${level1}"/*/; do
				[[ -d ${level2} ]] || continue
				level2="${level2%/}"
				if [[ -e "${level2}/.git" ]]; then
					register_worktree_dir "${level2}"
				else
					record_orphan "${level2}" not-a-worktree
				fi
			done
		done
	done
}

scan_roots

for extra in ${extra_repos[@]+"${extra_repos[@]}"}; do
	if ! canon="$(canonical "${extra}" 2>/dev/null)" || [[ ! -d ${canon} ]]; then
		record_repo "${extra}" missing
		count_blocked=$((count_blocked + 1))
		continue
	fi
	if ! git -C "${canon}" rev-parse --git-dir >/dev/null 2>&1; then
		record_repo "${canon}" not-a-repo
		count_blocked=$((count_blocked + 1))
		continue
	fi
	repo_set["${canon}"]=1
done

# Per-repo working state, populated by load_repo_state.
declare -A last_upstream=() # branch -> last-seen commit of its upstream
declare -A remote_tips=()   # tracking ref -> its commit after the fetch
declare -A dry_changes=()   # ref that a dry run did not change -> its commit or [gone]
declare -A pull_heads=()
pull_heads_loaded=false
declare -A branch_in_use=() # branch -> worktree that rebases or bisects it
declare -A branch_worktree=()
declare -A worktree_locked=()
declare -A worktree_detached=()   # resolved paths
declare -A worktree_registered=() # resolved path -> path as Git has it
main_worktree=""
main_branch=""

# Fetching with --prune deletes the tracking refs of the candidates.
# refs/prune-upstream keeps their commits for the runs that follow.
# A dry run deletes none, so it only reads.
remember_upstreams() {
	local repo branch tracking_ref sha
	repo="$1"
	last_upstream=()
	if [[ ${mode} == dry-run ]]; then
		load_recorded_upstreams "${repo}"
		while read -r branch tracking_ref; do
			[[ ${tracking_ref} == refs/remotes/* ]] || continue
			if sha="$(git -C "${repo}" rev-parse --verify --quiet "${tracking_ref}")"; then
				last_upstream["${branch}"]="${sha}"
			fi
		done < <(git -C "${repo}" for-each-ref --format='%(refname:lstrip=2) %(upstream)' refs/heads)
		return
	fi
	# First, because a leftover "a" would block recording "a/b".
	while IFS= read -r branch; do
		git -C "${repo}" show-ref --verify --quiet "refs/heads/${branch}" ||
			git -C "${repo}" update-ref -d "refs/prune-upstream/${branch}" || return 1
	done < <(git -C "${repo}" for-each-ref --format='%(refname:lstrip=2)' refs/prune-upstream)

	while read -r branch tracking_ref; do
		[[ ${tracking_ref} == refs/remotes/* ]] || continue
		if sha="$(git -C "${repo}" rev-parse --verify --quiet "${tracking_ref}")"; then
			printf 'update refs/prune-upstream/%s %s\n' "${branch}" "${sha}"
		fi
	done < <(git -C "${repo}" for-each-ref --format='%(refname:lstrip=2) %(upstream)' refs/heads) |
		git -C "${repo}" update-ref --stdin || return 1
	load_recorded_upstreams "${repo}"
}

load_recorded_upstreams() {
	local branch sha
	while read -r branch sha; do
		last_upstream["${branch}"]="${sha}"
	done < <(git -C "$1" for-each-ref --format='%(refname:lstrip=2) %(objectname)' refs/prune-upstream)
}

# fetch_remotes <repo>
# Sets remote_tips to the tracking refs as an apply run leaves them. A dry run
# downloads new commits but changes no ref, and records the changes in dry_changes.
fetch_remotes() {
	local repo changes line ref sha symref remote
	local -a options=(--all --prune --quiet) config=(-c maintenance.auto=false)
	repo="$1"
	remote_tips=()
	dry_changes=()
	if [[ ${mode} == dry-run ]]; then
		# --quiet would hide the changes, and parallel fetches write them to stderr.
		options=(--all --prune --no-progress --dry-run --porcelain --jobs=1)
		# Even with --dry-run, Git creates a missing <remote>/HEAD.
		while IFS= read -r remote; do
			config+=(-c "remote.${remote}.followRemoteHEAD=never")
		done < <(git -C "${repo}" remote)
	fi
	# Automatic maintenance unregisters missing worktrees without a check.
	changes="$(git -C "${repo}" "${config[@]}" fetch "${options[@]}")" || return 1

	if [[ ${mode} == dry-run ]]; then
		# Each line is "<flag> <old commit> <new commit> <ref>"; the flag can be a space.
		while IFS= read -r line; do
			read -r _ sha ref <<<"${line:2}"
			# "!" marks a rejected change.
			[[ -n ${ref} && ${line} != '!'* ]] || continue
			[[ ${line} != -* ]] || sha="[gone]"
			dry_changes["${ref}"]="${sha}"
			[[ ${sha} == "[gone]" || ${ref} != refs/remotes/* ]] || remote_tips["${ref}"]="${sha}"
		done <<<"${changes}"
	fi

	while read -r ref sha symref; do
		# <remote>/HEAD only repeats another ref.
		[[ -n ${symref} || -n ${dry_changes["${ref}"]:-} ]] || remote_tips["${ref}"]="${sha}"
	done < <(git -C "${repo}" for-each-ref --format='%(refname) %(objectname) %(symref)' refs/remotes)
}

# is_on_remote <repo> <tip>
# True when a remote branch contains the tip or a pull request has it as its head.
is_on_remote() {
	local repo tip missing
	repo="$1"
	tip="$2"
	missing="$(printf '%s\n' "${tip}" "${remote_tips[@]/#/^}" |
		git -C "${repo}" rev-list --max-count=1 --stdin)" || return 1
	[[ -z ${missing} ]] || is_pull_head "${repo}" "${tip}"
}

# is_pull_head <repo> <commit>
# GitHub keeps refs/pull/<n>/head after the branch is deleted, in the repository
# that the pull request was opened against.
is_pull_head() {
	local repo remote heads sha
	repo="$1"
	if [[ ${pull_heads_loaded} == false ]]; then
		pull_heads_loaded=true
		while IFS= read -r remote; do
			if ! heads="$(git -C "${repo}" ls-remote "${remote}" 'refs/pull/*/head')"; then
				error_msg "cannot list the pull requests of ${remote} for ${repo}"
				continue
			fi
			while IFS=$'\t' read -r sha _; do
				[[ -z ${sha} ]] || pull_heads["${sha}"]=1
			done <<<"${heads}"
		done < <(git -C "${repo}" remote)
	fi
	[[ -n ${pull_heads["$2"]:-} ]]
}

load_worktree_map() {
	local repo entry current_path first
	repo="$1"
	branch_worktree=()
	worktree_locked=()
	worktree_detached=()
	worktree_registered=()
	main_worktree=""
	main_branch=""
	current_path=""
	first=true
	while IFS= read -r -d '' entry; do
		case "${entry}" in
		worktree\ *)
			# -m: the worktree and its parent directories can be gone.
			current_path="$(readlink -m -- "${entry#worktree }")"
			worktree_registered["${current_path}"]="${entry#worktree }"
			if ${first}; then
				main_worktree="${current_path}"
				first=false
			fi
			;;
		detached)
			worktree_detached["${current_path}"]=1
			;;
		branch\ refs/heads/*)
			branch_worktree["${entry#branch refs/heads/}"]="${current_path}"
			if [[ ${current_path} == "${main_worktree}" ]]; then
				main_branch="${entry#branch refs/heads/}"
			fi
			;;
		locked*)
			worktree_locked["${current_path}"]=1
			;;
		esac
	done < <(git -C "${repo}" worktree list --porcelain -z)
	load_branches_in_use "${repo}"
}

# load_branches_in_use <repo>
# Git refuses to delete a branch that a worktree is rebasing or bisecting, but
# lists that worktree as detached.
load_branches_in_use() {
	local common_dir admin_dir file name worktree
	branch_in_use=()
	common_dir="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir)"
	for admin_dir in "${common_dir}/" "${common_dir}"/worktrees/*/; do
		worktree="${main_worktree}"
		[[ ${admin_dir} == "${common_dir}/" ]] || worktree="$(linked_worktree_path "${admin_dir}")" || continue
		for file in rebase-merge/head-name rebase-apply/head-name rebase-merge/update-refs BISECT_START; do
			[[ -f ${admin_dir}${file} ]] || continue
			while IFS= read -r name; do
				# update-refs also lists two commits for each ref.
				[[ ${file} != */update-refs || ${name} == refs/heads/* ]] || continue
				name="${name#refs/heads/}"
				[[ -z ${name} ]] || branch_in_use["${name}"]="${worktree}"
			done <"${admin_dir}${file}"
		done
	done
}

# linked_worktree_path <admin dir with a trailing slash>
linked_worktree_path() {
	local link
	link="$(cat "$1gitdir" 2>/dev/null)" || return 1
	# worktree.useRelativePaths stores the link relative to its directory.
	[[ ${link} == /* ]] || link="$1${link}"
	readlink -m -- "${link%/.git}"
}

# worktree_admin_dir <repo> <path>
# Prints the directory, with a trailing slash, where Git keeps a linked worktree's state.
worktree_admin_dir() {
	local common_dir admin_dir worktree
	common_dir="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir)" || return 1
	for admin_dir in "${common_dir}"/worktrees/*/; do
		worktree="$(linked_worktree_path "${admin_dir}")" || continue
		if [[ ${worktree} == "$(readlink -m -- "$2")" ]]; then
			printf '%s\n' "${admin_dir}"
			return
		fi
	done
	return 1
}

# was_moved <admin dir>
# True when the scan found the worktree elsewhere: it was moved without
# "git worktree move" and still works.
was_moved() {
	[[ -n ${found_git_dirs["$(canonical "$1")"]:-} ]]
}

# missing_worktree_history <repo> <registered path>
# What Git keeps for a missing worktree and deletes when it is unregistered: staged
# changes, the autostash of a rebase or merge, and submodule commits and stashes that are on no remote.
missing_worktree_history() {
	local admin_dir git_dir name
	admin_dir="$(worktree_admin_dir "$1" "$2")" || return 1
	set_aside_changes "${admin_dir%/}" ""
	staged_changes "${admin_dir%/}" ""
	[[ -d ${admin_dir}modules ]] || return 0
	while IFS= read -r -d '' git_dir; do
		git_dir="${git_dir%/HEAD}"
		[[ -d ${git_dir}/objects ]] || continue
		name="${git_dir#"${admin_dir}modules/"}"
		set_aside_changes "${git_dir}" " in ${name}"
		staged_changes "${git_dir}" " in ${name}"
		submodule_history "${git_dir}" "${name}" ||
			printf 'unreadable history in %s\n' "${git_dir}"
	done < <(find "${admin_dir}modules" -name HEAD -print0)
	wait "$!"
}

# detached_history <repo> <registered path> [<pushed commit>...]
# Commits that HEAD of a missing worktree is or was on, and that no branch, tag
# or remote has. Its reflog goes with the worktree.
detached_history() {
	local admin_dir reflog
	local -a commits pushed=("${@:3}")
	admin_dir="$(worktree_admin_dir "$1" "$2")" || return 1
	local -x GIT_DIR="${admin_dir%/}" GIT_WORK_TREE=/
	# Git ignores a reflog that it cannot open.
	[[ ! -e ${GIT_DIR}/logs || (-d ${GIT_DIR}/logs && -x ${GIT_DIR}/logs) ]] || return 1
	[[ ! -e ${GIT_DIR}/logs/HEAD || (-f ${GIT_DIR}/logs/HEAD && -r ${GIT_DIR}/logs/HEAD) ]] || return 1
	reflog="$(git reflog show --format=%H HEAD --)" || return 1
	mapfile -t commits <<<"HEAD${reflog:+$'\n'${reflog}}"
	printf '%s\n' "${commits[@]}" "${remote_tips[@]/#/^}" "${pushed[@]/#/^}" |
		git log --format='%H %s' --stdin --not --branches --tags
}

# set_aside_changes <git dir> <suffix for the message>
# Only these files name what a rebase or merge with autostash set aside.
set_aside_changes() {
	local file
	for file in "$1"/rebase-{merge,apply}/autostash "$1/MERGE_AUTOSTASH"; do
		[[ ! -s ${file} ]] || printf 'uncommitted changes set aside%s: %s\n' "$2" "$(<"${file}")"
	done
}

# staged_changes <git dir> <suffix for the message>
# What was staged may be in no commit. A drifted flake.lock of the worktree itself is
# disposable, as in classify_worktree_status.
staged_changes() {
	local staged
	[[ -e $1/index ]] || return 0
	# core.worktree of a submodule names the missing directory.
	if ! staged="$(GIT_DIR="$1" GIT_WORK_TREE=/ git diff-index --cached --name-status --ita-invisible-in-index --ignore-submodules=none HEAD --)"; then
		printf 'unreadable staged changes in %s\n' "$1"
	elif [[ -n ${staged} && ${staged}$2 != [MD]$'\tflake.lock' ]]; then
		staged="$(cut -f2- <<<"${staged}")"
		printf 'staged changes%s: %s\n' "$2" "${staged//$'\n'/, }"
	fi
}

# submodule_history <git dir> <name>
submodule_history() (
	# core.worktree names the missing directory.
	export GIT_DIR="$1" GIT_WORK_TREE=/
	# Git cannot list the reflog of an unborn HEAD, which may still name commits.
	git rev-parse --verify --quiet HEAD >/dev/null || return 1
	# Git ignores a reflog that it cannot open.
	[[ ! -e $1/logs || (-d $1/logs && -x $1/logs) ]] || return 1
	[[ ! -e $1/logs/HEAD || (-f $1/logs/HEAD && -r $1/logs/HEAD) ]] || return 1
	# The reflog has the commits that a detached HEAD has moved away from.
	reflog="$(git reflog show --format=%H HEAD --)" || return 1
	mapfile -t commits <<<"HEAD${reflog:+$'\n'${reflog}}"
	# Tags of a remote can be on none of its branches. Without an answer from it,
	# its tags count as local.
	pushed_tags=()
	if [[ -n $(git tag) ]]; then
		# Without these, git and ssh can open the SSH_ASKPASS dialog.
		export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS='' SSH_ASKPASS_REQUIRE=never
		mapfile -t pushed_tags < <(git remote | while IFS= read -r remote; do
			git ls-remote --tags --refs "${remote}" </dev/null || true
		done |
			cut -f1 | git cat-file --batch-check='%(objectname)' | sed '/ missing$/d')
	fi
	git log --format="unpushed commit in $2: %h %s" \
		--exclude=refs/stash --exclude='refs/remotes/*' --all "${commits[@]}" --not --remotes "${pushed_tags[@]}" -- || return 1
	stashes="$(git stash list --format="stash in $2: %gs")" || return 1
	# The list comes from the reflog, which can be gone while the stash is not.
	# A broken ref reads like a missing one.
	if [[ -z ${stashes} ]] && git show-ref --verify --quiet refs/stash; then
		stashes="$(git log -1 --format="stash in $2: %s" refs/stash --)" || return 1
	elif [[ -z ${stashes} && (-e $1/refs/stash || -e $1/logs/refs/stash) ]]; then
		return 1
	fi
	[[ -z ${stashes} ]] || printf '%s\n' "${stashes}"
)

default_branch_of() {
	local repo head_ref
	if head_ref="$(git -C "$1" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null)"; then
		printf '%s\n' "${head_ref#refs/remotes/origin/}"
	fi
}

# is_idle <git -C directory> <ref>
# True when the ref did not move for merged_after_days days. Commit dates cannot
# tell: a new branch starts at an old commit.
is_idle() {
	local entry
	# Without a reflog the age is unknown. An empty one has only expired entries.
	git -C "$1" reflog exists "$2" || return 1
	entry="$(git -C "$1" reflog show --date=unix --format=%gd --max-count=1 "$2" --)" || return 1
	[[ -n ${entry} ]] || return 0
	entry="${entry##*@\{}"
	entry="${entry%\}}"
	[[ ${entry} =~ ^[0-9]+$ ]] || return 1
	((now_epoch - entry >= 10#${merged_after_days} * 86400))
}

# find_landed <repo> <branch> <upstream> <tip>
# Sets landed to "merged" when the default branch of origin contains the tip, to
# "equivalent" when it has the same patches in other commits, and else to "".
# Only for idle branches that have no remote branch of their own.
find_landed() {
	local repo branch upstream tip default_ref default_tip worktree merges patches
	repo="$1"
	branch="$2"
	upstream="$3"
	tip="$4"
	landed=""
	[[ -n ${merged_after_days} && -n ${repo_default_branch} ]] || return 0
	[[ ${branch} != main && ${branch} != master ]] || return 0
	[[ ${branch} != "${repo_default_branch}" && ${branch} != "${main_branch}" ]] || return 0
	default_ref="refs/remotes/origin/${repo_default_branch}"
	[[ -z ${upstream} || ${upstream} == "${default_ref}" ]] || return 0
	# A push without -u sets no upstream.
	[[ -z ${remote_tips["refs/remotes/origin/${branch}"]:-} ]] || return 0
	default_tip="${remote_tips["${default_ref}"]:-}"
	[[ -n ${default_tip} ]] || return 0

	is_idle "${repo}" "refs/heads/${branch}" || return 0
	worktree="${branch_worktree[${branch}]:-}"
	[[ -z ${worktree} || ! -d ${worktree} ]] || is_idle "${worktree}" HEAD || return 0

	if git -C "${repo}" merge-base --is-ancestor "${tip}" "${default_tip}"; then
		landed=merged
		return 0
	fi
	# git cherry ignores merge commits, which can hold changes of their own.
	merges="$(git -C "${repo}" rev-list --merges --max-count=1 "${tip}" "^${default_tip}")" || return 0
	[[ -z ${merges} ]] || return 0
	patches="$(git -C "${repo}" cherry "${default_tip}" "${tip}")" || return 0
	[[ -z ${patches} || $'\n'${patches} == *$'\n+'* ]] || landed=equivalent
}

create_backup_ref() {
	local repo branch tip
	repo="$1"
	branch="$2"
	tip="$3"
	git -C "${repo}" update-ref "refs/prune-backup/${branch}/${now_epoch}" "${tip}"
}

expire_backup_refs() {
	local repo refname epoch cutoff
	repo="$1"
	[[ ${backup_retention_days} -gt 0 ]] || return 0
	cutoff=$((now_epoch - backup_retention_days * 86400))
	while IFS= read -r refname; do
		[[ -n ${refname} ]] || continue
		epoch="${refname##*/}"
		[[ ${epoch} =~ ^[0-9]+$ ]] || continue
		if [[ ${epoch} -lt ${cutoff} ]]; then
			git -C "${repo}" update-ref -d "${refname}" || return 1
			count_backups_expired=$((count_backups_expired + 1))
			log_line "backup-expired=${refname} repo=${repo}"
		fi
	done < <(git -C "${repo}" for-each-ref --format='%(refname)' refs/prune-backup)
}

# classify_worktree_status <worktree>
# Sets status_class to clean | flake-lock-only | dirty.
classify_worktree_status() {
	local worktree status line xy path
	worktree="$1"
	if ! status="$(git -C "${worktree}" status --porcelain=v1 --untracked-files=normal 2>/dev/null)"; then
		# A worktree whose state cannot be read is skip-and-report, not a crash.
		status_class=dirty
		return
	fi
	if [[ -z ${status} ]]; then
		status_class=clean
		return
	fi
	if [[ ${status} != *$'\n'* ]]; then
		line="${status}"
		xy="${line:0:2}"
		path="${line:3}"
		if [[ ${path} == "flake.lock" && ${xy} =~ ^[\ MD][\ MD]$ && ${xy} != "  " ]]; then
			status_class=flake-lock-only
			return
		fi
	fi
	status_class=dirty
}

discard_flake_lock_drift() {
	# Scoped discard explicitly requested by issue #201: flake.lock as the sole
	# dirty path in a stale worktree is disposable lockfile drift.
	git -C "$1" restore --source=HEAD --staged --worktree -- flake.lock
}

stash_dirty_state() {
	local worktree branch
	worktree="$1"
	branch="$2"
	git -C "${worktree}" stash push --include-untracked \
		-m "prune-stale-worktrees: ${branch} $(date -u +%Y%m%dT%H%M%SZ)" >/dev/null
}

remove_worktree_via_helper() {
	local repo worktree
	repo="$1"
	worktree="$2"
	helper_output="$(cd "${repo}" && "${remove_helper}" "${worktree}" 2>&1)"
}

remove_empty_container() {
	local parent
	parent="${1%/*}"
	if is_under_roots "${parent}" && [[ -d ${parent} && -z "$(ls -A "${parent}")" ]]; then
		rmdir "${parent}"
		log_line "removed-empty-dir=${parent}"
	fi
}

delete_branch() {
	local repo branch tip pushed
	repo="$1"
	branch="$2"
	tip="$3"
	pushed="$4"
	# The explicit return keeps the backup mandatory even when this function
	# runs in an if-condition context where errexit is suspended.
	[[ ${pushed} == merged ]] || create_backup_ref "${repo}" "${branch}" "${tip}" || return 1
	git -C "${repo}" branch -q -D "${branch}" || return 1
	git -C "${repo}" update-ref -d "refs/prune-upstream/${branch}"
}

# process_branch <repo> <branch> <tip> [<merged|equivalent>]
process_branch() {
	local repo branch tip landed worktree admin_dir missing_path missing_history pushed drift reason status_class
	repo="$1"
	branch="$2"
	tip="$3"
	landed="${4:-}"

	worktree="${branch_worktree[${branch}]:-none}"
	drift=""

	if ! branch_matches_filters "${branch}"; then
		record_branch "${repo}" "${branch}" "${worktree}" skipped excluded "" ""
		return
	fi

	if [[ ${branch} == main || ${branch} == master || ${branch} == "${repo_default_branch}" ]]; then
		record_branch "${repo}" "${branch}" "${worktree}" skipped protected "" ""
		return
	fi

	if [[ ${branch} == "${main_branch}" || ${worktree} == "${main_worktree}" ]]; then
		record_branch "${repo}" "${branch}" "${worktree}" skipped checked-out "" ""
		return
	fi

	if [[ -n ${landed} ]]; then
		pushed="${landed}"
	elif [[ -n ${last_upstream[${branch}]:-} ]]; then
		# A branch behind its upstream has nothing of its own.
		if git -C "${repo}" merge-base --is-ancestor "${tip}" "${last_upstream[${branch}]}" 2>/dev/null; then
			pushed=verified
		else
			pushed=unpushed
		fi
	else
		pushed=unverified
	fi
	if [[ -z ${landed} && ${pushed} != verified ]] && is_on_remote "${repo}" "${tip}"; then
		pushed=verified
	fi

	if [[ -n ${branch_in_use[${branch}]:-} ]]; then
		worktree="${branch_in_use[${branch}]}"
		if [[ ! -d ${worktree} ]]; then
			if ! missing_history="$(missing_worktree_history "${repo}" "${worktree}")"; then
				missing_history+="${missing_history:+$'\n'}unreadable submodule history"
			fi
			[[ -z ${missing_history} ]] || error_msg "missing worktree ${worktree}: ${missing_history}"
		fi
		record_branch "${repo}" "${branch}" "${worktree}" skipped in-use "${pushed}" ""
		count_blocked=$((count_blocked + 1))
		return
	fi

	if [[ -z ${landed} && ${pushed} != verified && ${mode} != force ]]; then
		record_branch "${repo}" "${branch}" "${worktree}" skipped "${pushed}" "${pushed}" ""
		count_blocked=$((count_blocked + 1))
		return
	fi

	if [[ ${worktree} != none ]]; then
		if ! is_under_roots "${worktree}"; then
			record_branch "${repo}" "${branch}" "${worktree}" skipped outside-roots "${pushed}" ""
			count_blocked=$((count_blocked + 1))
			return
		fi
		if [[ -n ${worktree_locked[${worktree}]:-} ]]; then
			record_branch "${repo}" "${branch}" "${worktree}" skipped locked "${pushed}" ""
			count_blocked=$((count_blocked + 1))
			return
		fi
		if [[ ! -d ${worktree} ]]; then
			missing_path="${worktree}"
			if admin_dir="$(worktree_admin_dir "${repo}" "${worktree_registered[${missing_path}]}")" && was_moved "${admin_dir}"; then
				record_branch "${repo}" "${branch}" "${worktree}" skipped moved "${pushed}" ""
				count_blocked=$((count_blocked + 1))
				return
			fi
			worktree=missing
			if ! missing_history="$(missing_worktree_history "${repo}" "${worktree_registered[${missing_path}]}")"; then
				missing_history+="${missing_history:+$'\n'}unreadable submodule history"
			fi
			if [[ -n ${missing_history} ]]; then
				error_msg "keeping missing worktree ${missing_path}: ${missing_history}"
				record_branch "${repo}" "${branch}" "${worktree}" skipped unpushed-submodule "${pushed}" ""
				count_blocked=$((count_blocked + 1))
				return
			fi
		fi
	fi

	if [[ ${worktree} != none && ${worktree} != missing ]]; then
		classify_worktree_status "${worktree}"
		case "${status_class}" in
		flake-lock-only)
			drift=present
			;;
		dirty)
			if [[ ${mode} != force ]]; then
				record_branch "${repo}" "${branch}" "${worktree}" skipped dirty "${pushed}" ""
				count_blocked=$((count_blocked + 1))
				return
			fi
			;;
		esac

		if [[ ${mode} == dry-run ]]; then
			record_branch "${repo}" "${branch}" "${worktree}" would-remove "" "${pushed}" "${drift}"
			count_would_remove=$((count_would_remove + 1))
			return
		fi

		if [[ ${status_class} == flake-lock-only ]]; then
			if ! discard_flake_lock_drift "${worktree}"; then
				record_branch "${repo}" "${branch}" "${worktree}" skipped flake-lock-restore-failed "${pushed}" "${drift}"
				count_blocked=$((count_blocked + 1))
				return
			fi
			drift=discarded
		elif [[ ${status_class} == dirty ]]; then
			if ! stash_dirty_state "${worktree}" "${branch}"; then
				record_branch "${repo}" "${branch}" "${worktree}" skipped stash-failed "${pushed}" ""
				count_blocked=$((count_blocked + 1))
				return
			fi
		fi

		if ! remove_worktree_via_helper "${repo}" "${worktree}"; then
			error_msg "helper refused ${worktree}: ${helper_output}"
			record_branch "${repo}" "${branch}" "${worktree}" skipped helper-refused "${pushed}" "${drift}"
			count_blocked=$((count_blocked + 1))
			return
		fi
		remove_empty_container "${worktree}"
	elif [[ ${mode} == dry-run ]]; then
		record_branch "${repo}" "${branch}" "${worktree}" would-remove "" "${pushed}" ""
		count_would_remove=$((count_would_remove + 1))
		return
	fi

	# Git refuses to delete a branch while its missing worktree is registered.
	if [[ ${worktree} == missing ]]; then
		if ! git -C "${repo}" worktree remove "${worktree_registered[${missing_path}]}"; then
			record_branch "${repo}" "${branch}" "${worktree}" skipped worktree-remove-failed "${pushed}" ""
			count_blocked=$((count_blocked + 1))
			return
		fi
		remove_empty_container "${missing_path}"
	fi

	if ! delete_branch "${repo}" "${branch}" "${tip}" "${pushed}"; then
		record_branch "${repo}" "${branch}" "${worktree}" skipped branch-delete-failed "${pushed}" "${drift}"
		count_blocked=$((count_blocked + 1))
		return
	fi
	record_branch "${repo}" "${branch}" "${worktree}" removed "" "${pushed}" "${drift}"
	count_removed=$((count_removed + 1))
}

# is_landed_detached <path> <admin dir>
# True when the worktree is idle and the default branch of origin contains its HEAD.
is_landed_detached() {
	local git_dir default_tip
	[[ -n ${merged_after_days} && -n ${repo_default_branch} ]] || return 1
	default_tip="${remote_tips["refs/remotes/origin/${repo_default_branch}"]:-}"
	[[ -n ${default_tip} ]] || return 1
	# Another repository can be at the path now.
	git_dir="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" || return 1
	[[ "$(canonical "${git_dir}")" == "$(canonical "$2")" ]] || return 1
	is_idle "$1" HEAD || return 1
	git -C "$1" merge-base --is-ancestor HEAD "${default_tip}"
}

# process_detached <repo>
# A worktree with a detached HEAD belongs to no branch, so the branches never
# lead to it.
process_detached() {
	local repo path registered admin_dir operation reason commits commit history kind landed drift status_class
	local -a pushed
	repo="$1"
	# --include asks for branches.
	[[ ${#include_globs[@]} -eq 0 ]] || return 0
	for path in "${!worktree_detached[@]}"; do
		[[ ${path} != "${main_worktree}" && -z ${worktree_locked[${path}]:-} ]] || continue
		is_under_roots "${path}" || continue
		registered="${worktree_registered[${path}]}"
		admin_dir="$(worktree_admin_dir "${repo}" "${registered}")" || continue
		if [[ -d ${path} ]]; then
			is_landed_detached "${path}" "${admin_dir}" || continue
			kind=worktree
			landed=merged
		else
			! was_moved "${admin_dir}" || continue
			kind="missing worktree"
			landed=""
		fi
		reason=""
		drift=""
		# An unfinished operation also detaches HEAD, and its state is only there.
		for operation in rebase-merge rebase-apply BISECT_START sequencer {MERGE,CHERRY_PICK,REVERT}_HEAD; do
			[[ ! -e ${admin_dir}${operation} ]] || reason=in-use
		done

		history=""
		if [[ -n ${landed} ]]; then
			classify_worktree_status "${path}"
			case "${status_class}" in
			flake-lock-only) drift=present ;;
			dirty) reason="${reason:-dirty}" ;;
			esac
		elif ! history="$(missing_worktree_history "${repo}" "${registered}")"; then
			history+="${history:+$'\n'}unreadable history"
		fi
		if commits="$(detached_history "${repo}" "${registered}")"; then
			pushed=()
			while read -r commit _; do
				if [[ -n ${commit} ]] && is_pull_head "${repo}" "${commit}"; then
					pushed+=("${commit}")
				fi
			done <<<"${commits}"
			[[ ${#pushed[@]} -eq 0 ]] ||
				commits="$(detached_history "${repo}" "${registered}" "${pushed[@]}")" ||
				commits="unreadable history"
		else
			commits="unreadable history"
		fi
		[[ -z ${commits} ]] || history+="${history:+$'\n'}commits on no branch: ${commits}"
		if [[ -n ${history} ]]; then
			error_msg "keeping ${kind} ${path}: ${history}"
			reason="${reason:-unsaved}"
		fi
		if [[ -n ${reason} ]]; then
			record_branch "${repo}" "(detached)" "${path}" skipped "${reason}" "${landed}" "${drift}"
			count_blocked=$((count_blocked + 1))
		elif [[ ${mode} == dry-run ]]; then
			record_branch "${repo}" "(detached)" "${path}" would-remove "" "${landed}" "${drift}"
			count_would_remove=$((count_would_remove + 1))
		elif [[ -n ${drift} ]] && ! discard_flake_lock_drift "${path}"; then
			record_branch "${repo}" "(detached)" "${path}" skipped flake-lock-restore-failed "${landed}" "${drift}"
			count_blocked=$((count_blocked + 1))
		elif [[ -n ${landed} ]] && ! remove_worktree_via_helper "${repo}" "${path}"; then
			error_msg "helper refused ${path}: ${helper_output}"
			record_branch "${repo}" "(detached)" "${path}" skipped helper-refused "${landed}" "${drift:+discarded}"
			count_blocked=$((count_blocked + 1))
		elif [[ -n ${landed} ]] || git -C "${repo}" worktree remove "${registered}"; then
			remove_empty_container "${path}"
			record_branch "${repo}" "(detached)" "${path}" removed "" "${landed}" "${drift:+discarded}"
			count_removed=$((count_removed + 1))
		else
			record_branch "${repo}" "(detached)" "${path}" skipped worktree-remove-failed "" ""
			count_blocked=$((count_blocked + 1))
		fi
	done
}

process_repo() {
	local repo branch upstream track tip landed
	repo="$1"
	pull_heads=()
	pull_heads_loaded=false

	if ! remember_upstreams "${repo}"; then
		error_msg "cannot record the upstream commits of ${repo}"
		record_repo "${repo}" failed
		count_blocked=$((count_blocked + 1))
		return
	fi

	if ! fetch_remotes "${repo}"; then
		error_msg "fetch failed for ${repo}"
		record_repo "${repo}" failed
		count_blocked=$((count_blocked + 1))
		return
	fi
	record_repo "${repo}" ok

	load_worktree_map "${repo}"
	repo_default_branch="$(default_branch_of "${repo}")"

	# Before the branches, because a branch that goes can hold its commits.
	process_detached "${repo}"

	# %1f (unit separator) keeps empty fields intact; tab would collapse as
	# IFS whitespace and shift fields for branches without an upstream.
	while IFS=$'\x1f' read -r branch upstream track tip; do
		[[ -n ${branch} ]] || continue
		[[ -z ${upstream} ]] || track="${dry_changes[${upstream}]:-${track}}"
		if [[ ${track} != "[gone]" ]]; then
			find_landed "${repo}" "${branch}" "${upstream}" "${tip}"
			if [[ -n ${landed} ]]; then
				process_branch "${repo}" "${branch}" "${tip}" "${landed}"
				continue
			fi
			if [[ -n ${upstream} ]]; then
				count_still_remote=$((count_still_remote + 1))
			else
				count_no_upstream=$((count_no_upstream + 1))
			fi
			continue
		fi
		process_branch "${repo}" "${branch}" "${tip}"
	done < <(git -C "${repo}" for-each-ref \
		--format='%(refname:lstrip=2)%1f%(upstream)%1f%(upstream:track)%1f%(objectname)' refs/heads)

	# No 'git worktree prune': the next run would take a skipped candidate whose
	# worktree it unregistered for a branch without one, and delete it.
	if [[ ${mode} != dry-run ]]; then
		if ! expire_backup_refs "${repo}"; then
			error_msg "backup ref expiry failed for ${repo}"
			count_blocked=$((count_blocked + 1))
		fi
	fi
}

if [[ ${#repo_set[@]} -eq 0 ]]; then
	error_msg "no repositories found under: ${roots[*]}"
fi

for repo_path in "${!repo_set[@]}"; do
	process_repo "${repo_path}"
done

summary_line="summary mode=${mode} removed=${count_removed} would-remove=${count_would_remove}"
summary_line+=" blocked=${count_blocked} orphans=${count_orphans}"
summary_line+=" still-remote=${count_still_remote} no-upstream=${count_no_upstream}"
summary_line+=" backups-expired=${count_backups_expired}"
log_line "${summary_line}"

if ${json_output}; then
	repos_tsv="$(printf '%s\n' ${repo_records[@]+"${repo_records[@]}"})"
	branches_tsv="$(printf '%s\n' ${branch_records[@]+"${branch_records[@]}"})"
	orphans_tsv="$(printf '%s\n' ${orphan_records[@]+"${orphan_records[@]}"})"
	jq -n \
		--arg mode "${mode}" \
		--arg repos "${repos_tsv}" \
		--arg branches "${branches_tsv}" \
		--arg orphans "${orphans_tsv}" \
		--argjson summary "{
      \"removed\": ${count_removed},
      \"wouldRemove\": ${count_would_remove},
      \"blocked\": ${count_blocked},
      \"orphans\": ${count_orphans},
      \"stillRemote\": ${count_still_remote},
      \"noUpstream\": ${count_no_upstream},
      \"backupsExpired\": ${count_backups_expired}
    }" '
    def rows($s): $s | split("\n") | map(select(length > 0) | split("\t"));
    def opt($v): if $v == "" then null else $v end;
    {
      version: 1,
      mode: $mode,
      repos: (rows($repos) | map(. as $r | {
        path: $r[0],
        fetch: $r[1],
        branches: (rows($branches) | map(select(.[0] == $r[0]) | {
          branch: (if .[1] == "(detached)" then null else .[1] end),
          worktree: (if .[2] == "none" then null else .[2] end),
          state: .[3],
          reason: opt(.[4]),
          pushed: opt(.[5]),
          flakeLockDrift: opt(.[6])
        }))
      })),
      orphans: (rows($orphans) | map({path: .[0], reason: .[1]})),
      summary: $summary
    }'
fi

if [[ ${mode} != dry-run && ${count_blocked} -gt 0 ]]; then
	exit 2
fi
exit 0
