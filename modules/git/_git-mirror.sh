# shellcheck shell=bash
# git-mirror.nix sets repos_file and jobs.
# shellcheck disable=SC2154
set -eu
umask 002

# Same two conditions the workers check, once, so an unusable root is
# one line instead of one per spec. Wording matches the per-spec
# messages so both read as the same failure. The worker checks stay:
# they are what stops a clone into a root that goes away mid-run.
log() { printf '%s git-mirror: %s\n' "$(date -Is)" "$*" >&2; }

if [ ! -d "$GIT_MIRROR_ROOT" ]; then
	log "mirror root $GIT_MIRROR_ROOT is absent, is the volume mounted?"
	exit 1
fi

require_mirror_root "$GIT_MIRROR_ROOT" "$GIT_MIRROR_STAMP_NAME"

# A worker resumes or deletes the partial clone it finds, so runs must not overlap.
exec 9<"$GIT_MIRROR_ROOT"
if ! flock --nonblock 9; then
	log "waiting for another run"
	flock 9
fi

grep -vE '^[[:space:]]*(#|$)' "$repos_file" |
	parallel --line-buffer -j"$jobs" git-mirror-sync-repo
