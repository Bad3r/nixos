usage() {
  cat <<'EOF'
git-fork-sync - pull a fork branch from origin and optional upstream

Usage:
  git-fork-sync [OPTIONS]
  git fork-sync [OPTIONS]

Pulls the current branch from origin. When an upstream remote exists,
pulls the same branch from upstream, then pushes the refreshed branch
back to origin.

Options:
  -c REPO_PATH              Run against this local repository path.
  -h, --help                Print this help and exit.

Examples:
  git fork-sync
  git fork-sync -c /data/projects/igit/fork-nixpkgs

Note:
  Git handles `git fork-sync --help` as a manpage lookup. Use
  `git fork-sync -h` or `git-fork-sync --help` for this help text.
EOF
}

die() {
  printf 'git fork-sync: %s\n' "$*" >&2
  exit 1
}

repo_path="."

while [[ $# -gt 0 ]]; do
  case "$1" in
    -c)
      if [[ -z "${2:-}" ]]; then
        die '-c requires a repo path'
      fi
      repo_path="$2"
      shift 2
      ;;
    -h|--help)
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

cd -- "$repo_path" || die "cannot access repo path: $repo_path"

git rev-parse --show-toplevel >/dev/null 2>&1 \
  || die 'not inside a Git worktree'
branch="$(git symbolic-ref --quiet --short HEAD)" \
  || die 'not on a branch'

git remote get-url origin >/dev/null 2>&1 \
  || die 'no origin remote found'

upstream_exists=false
if git remote get-url upstream >/dev/null 2>&1; then
  upstream_exists=true
else
  printf 'git fork-sync: warning: upstream remote not found; skipping upstream pull\n' >&2
fi

git pull --no-edit origin "$branch"
if $upstream_exists; then
  git pull --no-edit upstream "$branch"
fi
git push origin "$branch"
