#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C

prog_name="${0##*/}"

usage() {
	printf 'usage: %s [--force] <worktree-path>\n' "${prog_name}"
}

help() {
	usage
	cat <<'EOF_HELP'

Remove a linked git worktree after checking that it holds no local state.

Runs from any directory against the repository that owns the worktree. Refuses
the primary worktree, the worktree containing the current directory, and dirty,
untracked, or non-disposable ignored files, in the worktree or any submodule.
Also refuses a detached HEAD with commits that no branch, tag or remote holds,
a submodule commit or stash that is on no remote, and uncommitted changes that a
rebase or merge set aside: a linked worktree has its own HEAD, rebase state and
submodule repositories, which go with it. Commits that a detached
HEAD has already moved away from are not checked.
Git itself refuses a locked worktree.
Ignored files that the primary worktree has with the same content do not count.

Options:
  -f, --force  Skip the dirty-state checks and discard that state, printing it
               to stderr first. The primary-worktree and current-directory checks
               still apply.
  -h, --help   Show this help.
EOF_HELP
}

error_msg() {
	printf '%s: %s\n' "${prog_name}" "$1" >&2
}

# Keep untracked state, ignored secrets, and local config visible; drop only ignored cleanup noise.
readonly disposable_status_sed_script='\#^!! \.pre-commit-config\.yaml$#d
\#^!! result([.-][^/]*)?(/.*)?/?$#d
\#^!! (.*/)?[^/]*\.log$#d
\#^!! (.*/)?\.?log(/.*)?/?$#d
\#^!! (.*/)?[^/]*[cC][aA][cC][hH][eE][^/]*/.*$#d
\#^!! (.*/)?(\.clj-kondo|\.lsp|\.specify|\.direnv|\.kiro|tmp|\.tmp|\.code|\.tox|\.nox|\.vscode|\.idea|node_modules|\.wrangler)(/.*)?/?$#d
\#^!! (.*/)?[^/]*\.pyc$#d
\#^!! (.*/)?(\.DS_Store|Thumbs\.db)$#d
\#^!! (.*/)?[^/]*\.(swp|swo|tgz)$#d
\#^!! (.*/)?[^/]*~$#d'
export disposable_status_sed_script

filter_disposable_status() {
	sed -E "${disposable_status_sed_script}"
}

primary_worktree_root() {
	local entry
	entry="$(git -C "$1" worktree list --porcelain | head -n 1)"
	readlink -f "${entry#worktree }"
}

# Porcelain status of the worktree and its submodules, submodule paths prefixed,
# then the commits of a detached HEAD that no ref holds, the changes that a rebase
# or merge set aside, and the submodule commits and stashes that are on no remote.
# Lines matching sed script $2 are dropped; an empty script keeps everything.
worktree_state() {
	local sed_script
	sed_script="$2"
	export sed_script

	{
		git -C "$1" status --porcelain=v1 --untracked-files=all --ignored=matching ||
			printf 'unreadable worktree status\n'
	} | sed -E "${sed_script}"
	# shellcheck disable=SC2016 # This body runs inside git-submodule foreach.
	git -C "$1" submodule foreach --quiet --recursive '
    {
      git status --porcelain=v1 --untracked-files=all --ignored=matching ||
        printf "?? unreadable submodule status\n"
    } |
      sed -E "${sed_script}" |
      sed "s#^\(...\)#\1${displaypath}/#"
  ' || printf 'unreadable submodule status\n'
	# The branch stays in the repository; a detached HEAD goes with the worktree.
	if ! git -C "$1" symbolic-ref -q HEAD >/dev/null; then
		git -C "$1" log --format='commit on no branch: %h %s' HEAD --not --branches --tags --remotes -- ||
			printf 'unreadable history\n'
	fi
	set_aside_changes "$(git -C "$1" rev-parse --absolute-git-dir)" ""
	submodule_history "$1"
}

# set_aside_changes <git dir> <suffix for the message>
# Only these files name what an unfinished rebase or merge with autostash set
# aside, and the worktree can be clean meanwhile.
set_aside_changes() {
	local file
	for file in "$1"/rebase-{merge,apply}/autostash "$1/MERGE_AUTOSTASH"; do
		[[ ! -s ${file} ]] || printf 'uncommitted changes set aside%s: %s\n' "$2" "$(<"${file}")"
	done
}

# Submodule commits and stashes that are on no remote, also of submodules that
# are not checked out now: their repositories stay in the worktree's git directory.
submodule_history() {
	local git_dir modules_dir head name commits pushed_tags
	modules_dir="$(git -C "$1" rev-parse --absolute-git-dir)/modules"
	{
		git -C "$1" submodule foreach --quiet --recursive 'git rev-parse --absolute-git-dir' || true
		shopt -s globstar nullglob dotglob
		for head in "${modules_dir}"/**/HEAD; do
			[[ ! -d ${head%/*}/objects ]] || printf '%s\n' "${head%/*}"
		done
	} | sort -u | while IFS= read -r git_dir; do
		name="${git_dir#"${modules_dir}/"}"
		set_aside_changes "${git_dir}" " in ${name}"
		# core.worktree can name a directory that is gone.
		(
			export GIT_DIR="${git_dir}" GIT_WORK_TREE=/
			# The reflog has the commits that a detached HEAD has moved away from.
			# Git cannot read it while HEAD names a branch without commits, and
			# then git log fails too.
			# It ignores a reflog that it cannot open.
			[[ ! -e ${git_dir}/logs || (-d ${git_dir}/logs && -x ${git_dir}/logs) ]] || exit 1
			[[ ! -e ${git_dir}/logs/HEAD || (-f ${git_dir}/logs/HEAD && -r ${git_dir}/logs/HEAD) ]] || exit 1
			mapfile -t commits < <(git reflog show --format=%H HEAD --)
			# Tags of a remote can be on none of its branches. Without an answer
			# from it, its tags count as local.
			pushed_tags=()
			if [[ -n $(git tag) ]]; then
				# Without these, git and ssh can open the SSH_ASKPASS dialog.
				export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS='' SSH_ASKPASS_REQUIRE=never
				mapfile -t pushed_tags < <(git remote | while IFS= read -r remote; do
					git ls-remote --tags --refs "${remote}" </dev/null || true
				done |
					cut -f1 | git cat-file --batch-check='%(objectname)' | sed '/ missing$/d')
			fi
			git log --format="unpushed commit in ${name}: %h %s" \
				--exclude=refs/stash --all HEAD "${commits[@]}" --not --remotes "${pushed_tags[@]}" -- || exit 1
			stashes="$(git stash list --format="stash in ${name}: %gs")" || exit 1
			# The list comes from the reflog, which can be gone while the stash is not.
			# A broken ref reads like a missing one.
			if [[ -z ${stashes} ]] && git show-ref --verify --quiet refs/stash; then
				stashes="$(git log -1 --format="stash in ${name}: %s" refs/stash --)" || exit 1
			elif [[ -z ${stashes} && (-e ${git_dir}/refs/stash || -e ${git_dir}/logs/refs/stash) ]]; then
				exit 1
			fi
			[[ -z ${stashes} ]] || printf '%s\n' "${stashes}"
		) || printf 'unreadable history in %s\n' "${name}"
	done
}

# drop_primary_copies <worktree> <primary worktree>
# Drops the ignored paths whose content the primary worktree also has: tools copy
# ignored files into new worktrees. Git quotes unusual names, and those stay listed.
drop_primary_copies() {
	local line path
	while IFS= read -r line; do
		path="${line#'!! '}"
		if [[ ${line} != '!! '* || ${path} == '"'* ]] || ! is_primary_copy "$1/${path%/}" "$2/${path%/}"; then
			printf '%s\n' "${line}"
		fi
	done
}

# is_primary_copy <path> <path in the primary worktree>
is_primary_copy() {
	local differences line status=0
	differences="$(diff -rq --no-dereference -- "$1" "$2" 2>&1)" || status=$?
	[[ ${status} -le 1 ]] || return 1
	while IFS= read -r line; do
		# The primary worktree can have more files.
		[[ -z ${line} || (${line} != "Only in $1"[:/]* && ${line} == "Only in $2"[:/]*) ]] || return 1
	done <<<"${differences}"
}

require_clean_worktree() {
	local state
	state="$(worktree_state "$1" "${disposable_status_sed_script}" | drop_primary_copies "$1" "$2")"
	if [[ -n ${state} ]]; then
		error_msg "refusing to remove worktree with dirty, untracked, ignored, or unpushed local state: $1"
		printf '%s\n' "${state}" >&2
		exit 1
	fi
}

report_discarded_state() {
	local state
	state="$(worktree_state "$1" "")"
	if [[ -n ${state} ]]; then
		error_msg "--force discards this state in $1:"
		printf '%s\n' "${state}" >&2
	fi
}

main() {
	local repo_root worktree_path
	local force=false

	while [[ $# -gt 0 ]]; do
		case "$1" in
		-h | --help)
			help
			exit 0
			;;
		-f | --force)
			force=true
			shift
			;;
		--)
			shift
			break
			;;
		-*)
			error_msg "unknown option: $1"
			usage >&2
			exit 64
			;;
		*)
			break
			;;
		esac
	done

	if [[ $# -ne 1 ]]; then
		usage >&2
		exit 64
	fi

	worktree_path="$(git -C "$1" rev-parse --show-toplevel)"
	worktree_path="$(readlink -f "${worktree_path}")"
	repo_root="$(primary_worktree_root "${worktree_path}")"

	if [[ ${worktree_path} == "${repo_root}" ]]; then
		error_msg "refusing to remove the primary worktree: ${worktree_path}"
		exit 1
	fi
	if [[ $(readlink -f .)/ == "${worktree_path}"/* ]]; then
		error_msg "refusing to remove the worktree containing the current directory: ${worktree_path}"
		exit 1
	fi

	if [[ ${force} == true ]]; then
		report_discarded_state "${worktree_path}"
	else
		require_clean_worktree "${worktree_path}" "${repo_root}"
	fi

	git -C "${repo_root}" worktree remove --force "${worktree_path}"
}

main "$@"
