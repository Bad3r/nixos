# shellcheck shell=bash
usage() {
	cat <<'EOF'
git-fork-reset - reset a fork branch to the matching upstream branch

Usage:
  git-fork-reset [OPTIONS]
  git fork-reset [OPTIONS]

Resets the current branch to upstream/<current-branch>. Commits that
upstream does not have are listed before the prompt. If local
tracked changes, untracked files, or ignored files are present, they
are first captured with `git stash --all` and the stash is kept for
recovery. By default, the refreshed branch is pushed to origin with
--force-with-lease.

Options:
  --no-push                 Reset locally without pushing origin.
  -c REPO_PATH              Run against this local repository path.
  -y, --yes                 Confirm without an interactive prompt.
  --dry-run                 Print operations without changing state.
  --upstream REPO           Upstream repo to add when the remote is missing.
                            Accepts owner/repo, GitHub URLs, or fully
                            qualified Git remotes.
  --upstream-remote NAME    Upstream remote name. Default: upstream.
  --origin-remote NAME      Push remote name. Default: origin.
  -h, --help                Print this help and exit.

Examples:
  git fork-reset --yes
  git fork-reset -c /path/to/fork
  git fork-reset --no-push
  git fork-reset --upstream owner/repo
  git-fork-reset --dry-run

Note:
  Git handles `git fork-reset --help` as a manpage lookup. Use
  `git fork-reset -h` or `git-fork-reset --help` for this help text.
EOF
}

die() {
	printf 'git fork-reset: %s\n' "$*" >&2
	exit 1
}

print_command() {
	printf '+'
	printf ' %q' "$@"
	printf '\n'
}

confirm_reset() {
	if $assume_yes; then
		return 0
	fi

	if [[ ! -t 0 ]]; then
		die 'refusing to prompt with non-tty stdin; pass --yes to confirm'
	fi

	local reply
	read -r -p 'Reset this branch and discard the working tree? [y/N] ' reply
	case "${reply,,}" in
	y | yes) ;;
	*) die 'aborted' ;;
	esac
}

normalize_upstream_url() {
	local input="$1"
	input="${input%/}"

	if [[ -z "$input" ]]; then
		return 1
	fi

	case "$input" in
	https://github.com/*.git | git@github.com:*.git)
		printf '%s\n' "$input"
		;;
	https://github.com/* | git@github.com:*)
		printf '%s.git\n' "$input"
		;;
	github.com/*)
		printf 'https://%s.git\n' "${input%.git}"
		;;
	*://* | *@*:*)
		printf '%s\n' "$input"
		;;
	[!./]*/[!./]*)
		if [[ "$input" == */*/* ]]; then
			return 1
		fi
		printf 'https://github.com/%s.git\n' "${input%.git}"
		;;
	*)
		return 1
		;;
	esac
}

validate_remote_name() {
	local label="$1"
	local name="$2"

	if [[ -z "$name" || "$name" == -* || "$name" == *[[:space:]]* ]]; then
		die "invalid $label remote name: $name"
	fi
}

push=true
assume_yes=false
dry_run=false
repo_path="."
upstream_input=""
upstream_remote="upstream"
origin_remote="origin"

while [[ $# -gt 0 ]]; do
	case "$1" in
	--no-push)
		push=false
		shift
		;;
	-c)
		if [[ -z "${2:-}" ]]; then
			die '-c requires a repo path'
		fi
		repo_path="$2"
		shift 2
		;;
	-y | --yes)
		assume_yes=true
		shift
		;;
	--dry-run)
		dry_run=true
		shift
		;;
	--upstream)
		if [[ -z "${2:-}" ]]; then
			die '--upstream requires an argument'
		fi
		upstream_input="$2"
		shift 2
		;;
	--upstream=*)
		upstream_input="${1#*=}"
		if [[ -z "$upstream_input" ]]; then
			die '--upstream= requires a non-empty argument'
		fi
		shift
		;;
	--upstream-remote)
		if [[ -z "${2:-}" ]]; then
			die '--upstream-remote requires an argument'
		fi
		upstream_remote="$2"
		shift 2
		;;
	--upstream-remote=*)
		upstream_remote="${1#*=}"
		if [[ -z "$upstream_remote" ]]; then
			die '--upstream-remote= requires a non-empty argument'
		fi
		shift
		;;
	--origin-remote)
		if [[ -z "${2:-}" ]]; then
			die '--origin-remote requires an argument'
		fi
		origin_remote="$2"
		shift 2
		;;
	--origin-remote=*)
		origin_remote="${1#*=}"
		if [[ -z "$origin_remote" ]]; then
			die '--origin-remote= requires a non-empty argument'
		fi
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	--)
		shift
		if [[ $# -gt 0 ]]; then
			die 'unexpected positional arguments'
		fi
		break
		;;
	-*)
		die "unknown option: $1"
		;;
	*)
		die "unexpected argument: $1"
		;;
	esac
done

validate_remote_name upstream "$upstream_remote"
validate_remote_name origin "$origin_remote"

cd -- "$repo_path" || die "cannot access repo path: $repo_path"

repo_root="$(git rev-parse --show-toplevel 2>/dev/null)" ||
	die 'not inside a Git worktree'
branch="$(git symbolic-ref --quiet --short HEAD)" ||
	die 'not on a branch; refusing to reset detached HEAD'

upstream_missing=false
upstream_url=""
if ! git remote get-url "$upstream_remote" >/dev/null 2>&1; then
	upstream_missing=true
	if [[ -z "$upstream_input" ]]; then
		if [[ ! -t 0 ]]; then
			die "no $upstream_remote remote found; pass --upstream"
		fi
		printf 'No %s remote found.\n' "$upstream_remote"
		printf 'Enter upstream repo, e.g. NixOS/nixpkgs or https://github.com/NixOS/nixpkgs.git: '
		IFS= read -r upstream_input
	fi

	upstream_url="$(normalize_upstream_url "$upstream_input")" ||
		die "invalid upstream repo: $upstream_input"
elif [[ -n "$upstream_input" ]]; then
	printf 'git fork-reset: %s remote already exists; ignoring --upstream\n' "$upstream_remote" >&2
fi

if $push && ! git remote get-url "$origin_remote" >/dev/null 2>&1; then
	die "no $origin_remote remote found"
fi

fetch_ref="+refs/heads/$branch:refs/remotes/$upstream_remote/$branch"
target_ref="refs/remotes/$upstream_remote/$branch"

if git rev-parse --verify --quiet "$target_ref^{commit}" >/dev/null; then
	target_commit="$(git rev-parse --short "$target_ref")"
else
	target_commit='unknown until fetch'
fi

dirty_output="$(git status --porcelain --untracked-files=all --ignored=matching)"
has_local_state=false
if [[ -n "$dirty_output" ]]; then
	has_local_state=true
fi

printf 'Repository: %s\n' "$repo_root"
printf 'Branch: %s\n' "$branch"
printf 'Reset target: %s (%s)\n' "$target_ref" "$target_commit"
if $has_local_state; then
	printf 'Local state: will be backed up with git stash --all before reset\n'
else
	printf 'Local state: clean\n'
fi
if $push; then
	printf 'Push: %s %s:%s with --force-with-lease\n' "$origin_remote" "$branch" "$branch"
else
	printf 'Push: skipped because --no-push was passed\n'
fi

origin_ref="refs/remotes/$origin_remote/$branch"
timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
stash_message="git-fork-reset backup: $branch $timestamp"

if $dry_run; then
	if $upstream_missing; then
		print_command git remote add "$upstream_remote" "$upstream_url"
	fi
	print_command git fetch "$upstream_remote" "$fetch_ref"
	if $push; then
		printf 'If %s has the branch:\n' "$origin_remote"
		print_command git fetch "$origin_remote" "+refs/heads/$branch:$origin_ref"
	fi
	if $has_local_state; then
		print_command git stash push --all --message "$stash_message"
	fi
	print_command git reset --hard "$target_ref"
	if $push; then
		print_command git push --force-with-lease="$branch:FETCHED_COMMIT" "$origin_remote" "$branch:$branch"
	fi
	exit 0
fi

# A remote added for a reset that does not happen would make the next run
# ignore --upstream.
remote_added=false
trap 'if $remote_added; then git remote remove "$upstream_remote"; fi' EXIT
if $upstream_missing; then
	git remote add "$upstream_remote" "$upstream_url"
	remote_added=true
fi

git fetch "$upstream_remote" "$fetch_ref"
target_commit="$(git rev-parse --short "$target_ref")" ||
	die "fetched branch was not available at $target_ref"
printf 'Fetched target: %s (%s)\n' "$target_ref" "$target_commit"

# The push may only replace the commits that are listed here.
head_commit="$(git rev-parse HEAD)"
dropped_from=("$head_commit")
origin_commit=""
if $push; then
	origin_line="$(git ls-remote "$origin_remote" "refs/heads/$branch")"
	if [[ -n "$origin_line" ]]; then
		git fetch "$origin_remote" "+refs/heads/$branch:$origin_ref"
		origin_commit="$(git rev-parse "$origin_ref")"
		dropped_from+=("$origin_commit")
	fi
fi
# Without the merges of the sync workflow, which would hide the own commits.
dropped_count="$(git rev-list --count --no-merges "${dropped_from[@]}" --not "$target_ref")"
if ((dropped_count > 0)); then
	printf 'Commits that upstream does not have, removed by the reset: %s\n' "$dropped_count"
	git --no-pager log --oneline --no-merges --max-count=50 "${dropped_from[@]}" --not "$target_ref"
	if ((dropped_count > 50)); then
		printf '... and %s more\n' "$((dropped_count - 50))"
	fi
fi

confirm_reset

# Commits and files can change during the fetch and the prompt.
if [[ "$(git symbolic-ref --quiet --short HEAD)" != "$branch" || "$(git rev-parse HEAD)" != "$head_commit" ]]; then
	die 'the branch changed in the meantime; run it again'
fi
dirty_output="$(git status --porcelain --untracked-files=all --ignored=matching)"
if [[ -n "$dirty_output" ]]; then
	stash_before="$(git rev-parse --verify --quiet refs/stash || true)"
	git stash push --all --message "$stash_message"
	stash_after="$(git rev-parse --verify --quiet refs/stash || true)"
	if [[ -n "$stash_after" && "$stash_after" != "$stash_before" ]]; then
		stash_line="$(git stash list --format='%gd %h %s' -n 1)"
		printf 'Backup created: %s\n' "$stash_line"
	elif [[ -n "$(git status --porcelain --untracked-files=all)" ||
		-n "$(git -C "$repo_root" ls-files --others)" ]]; then
		# Git lists empty ignored directories, but cannot stash them.
		die 'expected to create a backup stash, but refs/stash did not change'
	fi
fi

git reset --hard "$target_ref"
remote_added=false

if $push; then
	git push --force-with-lease="$branch:$origin_commit" "$origin_remote" "$branch:$branch"
else
	printf 'Skipped push because --no-push was passed.\n'
fi
