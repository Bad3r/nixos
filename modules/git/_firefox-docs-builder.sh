# shellcheck shell=bash
# _firefox-docs-builder.nix sets the options.
# shellcheck disable=SC2154
set -euo pipefail

log() { printf '%s firefox-docs: %s\n' "$(date -Is)" "$*" >&2; }

has_docs_output() {
	[ -d "$1" ] && [ -n "$(find "$1" -mindepth 1 -maxdepth 1 -print -quit)" ]
}

# The published tree stays whatever its date, because a clock that stepped back
# makes it look old.
prune_artifacts() {
	prune_root="$1"
	label="$2"
	keep="$prune_root/$3"

	[ -d "$prune_root" ] || return 0

	kept=0
	if [ -d "$keep" ]; then
		kept=1
	fi
	find "$prune_root" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\0' |
		sort -z -nr |
		while IFS= read -r -d "" entry; do
			old_path=${entry#* }
			if [ "$old_path" = "$keep" ]; then
				continue
			fi
			if [ "$kept" -lt "$max_revisions" ]; then
				kept=$((kept + 1))
				continue
			fi
			log "pruning old Firefox docs $label: $old_path"
			find "$old_path" -depth -mindepth 1 -delete
			rmdir "$old_path"
		done
}

remove_tmp_trees() {
	find "$output_root/revisions" "$output_root/linkcheck" -mindepth 1 -maxdepth 1 -type d -name '.tmp-*' -exec rm -r -- {} +
}

# Replaces an older tree of the same revision in one step, because it can be published.
# The older one keeps the temporary name until "current" points to the new one.
install_tree() {
	if [ -e "$2" ]; then
		mv --exchange -T -- "$1" "$2"
	else
		mv -T -- "$1" "$2"
	fi
}

# The lock file sits inside the mirror root, so creating its parent here
# would put the root back on the root filesystem whenever the volume holding
# it is absent.
require_mirror_root "$mirror_root" "$stamp_name"

# Below the guard, so it can only create paths under a root the stamp
# proves is on the mounted volume. Still needed: repoPath and outputRoot
# are unconstrained strings, so the lock file's parent is not always the
# root itself, and the redirection below would fail with ENOENT.
mkdir -p "$(dirname "$lock_file")"
exec 9>"$lock_file"
flock 9

if [ ! -d "$repo_path/.git" ]; then
	log "skipping; $repo_path is not a git checkout"
	exit 0
fi

if [ ! -x "$repo_path/mach" ]; then
	log "skipping; $repo_path/mach is missing or not executable"
	exit 0
fi

if ! sha=$(git -C "$repo_path" rev-parse --verify HEAD 2>/dev/null); then
	log "skipping; $repo_path has no valid HEAD"
	exit 0
fi

dirty_before=$(git -C "$repo_path" status --porcelain --untracked-files=no)
if [ -n "$dirty_before" ]; then
	log "refusing to build from a dirty Firefox checkout"
	printf '%s\n' "$dirty_before" >&2
	exit 1
fi

marker="$output_root/last-built-revision"
revision_root="$output_root/revisions/$sha"
savedir="$revision_root/$format_name"
if [ "$linkcheck" = true ]; then
	linkcheck_root="$output_root/linkcheck/$sha"
fi
build_marker="$sha $build_inputs"
current_target=$(readlink "$output_root/current" 2>/dev/null || true)
already_current=false
if [ -r "$marker" ] &&
	[ "$(cat "$marker")" = "$build_marker" ] &&
	[ "$current_target" = "$savedir" ] &&
	has_docs_output "$savedir"; then
	already_current=true
fi
if [ "$linkcheck" = true ]; then
	if [ "$already_current" = true ] && [ ! -d "$linkcheck_root" ]; then
		already_current=false
	fi
fi
if [ "$already_current" = true ]; then
	touch "$revision_root"
	if [ "$linkcheck" = true ]; then
		touch "$linkcheck_root"
	fi
	prune_artifacts "$output_root/revisions" "revision" "$sha"
	prune_artifacts "$output_root/linkcheck" "linkcheck" "$sha"
	log "skipping; docs for $sha ($format_name) are already current"
	exit 0
fi

mkdir -p "$output_root/revisions" "$output_root/linkcheck" "$output_root/state" "$output_root/cache"

# A build gets its final name once it is complete. One that failed or was killed
# leaves its tree behind.
remove_tmp_trees
tmp_revision="$output_root/revisions/.tmp-$sha"
tmp_linkcheck="$output_root/linkcheck/.tmp-$sha"

args=(
	doc
	--format "$format_name"
	--outdir "$tmp_revision"
	--no-open
	--no-serve
)
if [ "$archive" = true ]; then
	args+=(--archive)
fi
if [ -n "$jobs" ]; then
	args+=(-j "$jobs")
fi
if [ "$disable_warnings_check" = true ]; then
	args+=(--disable-warnings-check)
fi
if [ "$verbose" = true ]; then
	args+=(--verbose)
fi
if [ "$no_autodoc" = true ]; then
	args+=(--no-autodoc)
fi
if [ -n "$docs_path" ]; then
	args+=("$docs_path")
fi

log "building Firefox docs for $sha"
(
	cd "$repo_path"
	MOZ_AUTOMATION=1 \
		MOZBUILD_STATE_PATH="$output_root/state" \
		XDG_CACHE_HOME="$output_root/cache" \
		./mach "${args[@]}"
)

if [ "$linkcheck" = true ]; then
	linkcheck_args=(
		doc
		--outdir "$tmp_linkcheck"
		--no-open
		--no-serve
		--linkcheck
	)
	if [ "$verbose" = true ]; then
		linkcheck_args+=(--verbose)
	fi
	if [ -n "$docs_path" ]; then
		linkcheck_args+=("$docs_path")
	fi

	log "checking Firefox docs links for $sha"
	(
		cd "$repo_path"
		MOZ_AUTOMATION=1 \
			MOZBUILD_STATE_PATH="$output_root/state" \
			XDG_CACHE_HOME="$output_root/cache" \
			./mach "${linkcheck_args[@]}"
	)
fi

if ! has_docs_output "$tmp_revision/$format_name"; then
	log "expected $tmp_revision/$format_name to contain generated docs"
	exit 1
fi

dirty_after=$(git -C "$repo_path" status --porcelain --untracked-files=no)
if [ -n "$dirty_after" ]; then
	log "warning: Firefox checkout has tracked edits after building docs; git-mirror will stash them during the next sync"
	printf '%s\n' "$dirty_after" >&2
fi

install_tree "$tmp_revision" "$revision_root"
if [ "$linkcheck" = true ]; then
	install_tree "$tmp_linkcheck" "$linkcheck_root"
fi

tmp_link="$output_root/current.tmp"
ln -sfnT "$savedir" "$tmp_link"
mv -Tf "$tmp_link" "$output_root/current"

printf '%s\n' "$build_marker" >"$marker.tmp"
mv -Tf "$marker.tmp" "$marker"
remove_tmp_trees

touch "$revision_root"
if [ "$linkcheck" = true ]; then
	touch "$linkcheck_root"
fi
prune_artifacts "$output_root/revisions" "revision" "$sha"
prune_artifacts "$output_root/linkcheck" "linkcheck" "$sha"

log "published $output_root/current"
