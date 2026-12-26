{ pkgs, mkStampGuard }:
pkgs.writeShellApplication {
  name = "git-mirror-sync-repo";
  runtimeInputs = with pkgs; [
    git
    coreutils
    findutils
    gawk
    psmisc
    util-linux
    python3
  ];
  text = ''
    set -eu
    spec="$1"
    max_backups="$GIT_MIRROR_MAX_BACKUPS"

    log() { printf '%s %s\n' "$(date -Is)" "$*" >&2; }

    retry_git() {
      label="$1"
      shift
      attempt=1
      delay=15

      while true; do
        if "$@"; then
          return 0
        else
          status="$?"
        fi
        if [ "$attempt" -ge 3 ]; then
          log "$spec: $label failed after $attempt attempts"
          return "$status"
        fi

        log "$spec: $label failed (attempt $attempt/3), retrying in ''${delay}s"
        sleep "$delay"
        attempt=$((attempt + 1))
        delay=$((delay * 2))
      done
    }

    run_maintenance() {
      # maintenance run exits 0 without running any task while this lock exists.
      lock="$(git -C "$dir" rev-parse --path-format=absolute --git-path objects/maintenance.lock)"
      # git holds the lock open for its whole run.
      if [ -e "$lock" ] && ! fuser -s "$lock"; then
        log "$spec: removing stale maintenance lock $lock"
        rm -f "$lock"
      fi
      if [ -e "$lock" ]; then
        log "$spec: maintenance lock $lock is held by a running process"
        exit 1
      fi
      git -C "$dir" -c maintenance.commit-graph.auto=1 maintenance run --auto || { log "$spec: maintenance failed"; exit 1; }
    }

    clone_partial() {
      rm -rf "$partial"
      git clone --no-checkout "$url" "$partial"
    }

    stage_unfinished_update() {
      # A killed reset has written files that upstream added, but not the index.
      # Staged, they go into the stash instead of counting as local files.
      target="$(cat "$update_mark")"
      if git -C "$dir" cat-file -e "$target^{commit}"; then
        # What is staged already goes into the stash as it is.
        declare -A staged=()
        while IFS= read -r -d "" path; do
          staged[$path]=1
        done < <(git -C "$dir" diff --cached --no-renames --ignore-submodules=all --name-only --diff-filter=A -z HEAD --)
        git -C "$dir" diff --no-renames --ignore-submodules=all --name-only --diff-filter=A -z HEAD "$target" -- |
          while IFS= read -r -d "" path; do
            [ -z "''${staged[$path]:-}" ] || continue
            # Behind a link is another file, not one that the reset wrote.
            parent="$path"
            while [[ $parent == */* ]]; do
              parent="''${parent%/*}"
              [ ! -L "$dir/$parent" ] || continue 2
            done
            if [ -f "$dir/$path" ] || [ -L "$dir/$path" ]; then
              printf '%s\0' "$path"
            fi
          done |
          git -C "$dir" update-index --add --replace -z --stdin
      fi
    }

    clear_stale_locks() {
      # A run killed mid-fetch or mid-reset leaves ref and index locks that git
      # never clears. A ref lock fails every later prune of its ref, the
      # packed-refs lock every later prune, and the HEAD and index locks every
      # later stash and reset. A leftover packed-refs.new blocks the prune like
      # its lock, and the two object locks fail every later maintenance run. A
      # reflog lock fails the expiry in it, or every later stash drop.
      # A live lock exists for seconds at most.
      stale="$(find "$dir/.git" \( -path "$dir/.git/refs/*.lock" \
        -o -path "$dir/.git/packed-refs.lock" -o -path "$dir/.git/packed-refs.new" \
        -o -path "$dir/.git/logs/*.lock" \
        -o -path "$dir/.git/HEAD.lock" -o -path "$dir/.git/index.lock" \
        -o -path "$dir/.git/objects/info/commit-graphs/commit-graph-chain.lock" \
        -o -path "$dir/.git/objects/pack/multi-pack-index.lock" \) \
        -type f -mmin +60 -print -delete)"
      if [ -n "$stale" ]; then
        log "$spec: removed stale locks: $stale"
      fi
    }

    clear_stale_packs() {
      # A killed fetch leaves its partial pack, which a geometric repack never
      # deletes. A day is longer than any live fetch.
      stale="$(find "$dir/.git/objects/pack" -name 'tmp_*' -type f -mmin +1440 -print -delete)"
      if [ -n "$stale" ]; then
        log "$spec: removed partial packs: $stale"
      fi
    }

    url_to_dir_name() {
      printf '%s\n' "$1" | awk '
        {
          value = $0
          sub(/^[[:alpha:]][[:alnum:].+-]*:\/\//, "", value)
          sub(/[?#].*$/, "", value)
          sub(/\/$/, "", value)
          sub(/\.git$/, "", value)
          count = split(value, parts, "/")
          host = parts[1]
          sub(/^www\./, "", host)
          sub(/\.(com|org|net)$/, "", host)
          output = host
          for (i = 2; i <= count; i++) {
            if (parts[i] != "") {
              output = output "-" parts[i]
            }
          }
          gsub(/[^[:alnum:]._-]/, "-", output)
          gsub(/-+/, "-", output)
          gsub(/^-|-$/, "", output)
          print output
        }'
    }

    case "$spec" in
      http://*|https://*)
        url="$spec"
        dir="$GIT_MIRROR_ROOT/$(url_to_dir_name "$spec")"
        ;;
      *)
        url="https://github.com/$spec.git"
        dir="$GIT_MIRROR_ROOT/$(printf '%s' "$spec" | tr '/' '-')"
        ;;
    esac

    # local-mirrors-root.service provisions the root only while the volume
    # holding it is mounted, so an absent root means an absent volume.
    # Ahead of the lock blocks below, not just of git clone: both docs lock
    # files sit directly in the root, so their mkdir -p would recreate it on
    # the root filesystem and hand every later spec a passing -d test.
    if [ ! -d "$GIT_MIRROR_ROOT" ]; then
      log "$spec: mirror root $GIT_MIRROR_ROOT is absent, is the volume mounted?"
      exit 1
    fi

    # local-mirrors-root.service writes the stamp, and its condition holds
    # only while the volume is mounted, so the stamp can exist only on that
    # volume. No mode bit can stand in for it: the tmpfiles rule this
    # replaced wrote 2775 onto the stray root it left on /, setgid
    # included, and any mkdir plus chmod g+s reproduces that.
    ${mkStampGuard {
      rootRef = "$GIT_MIRROR_ROOT";
      stampRef = "$GIT_MIRROR_STAMP_NAME";
      logPrefix = "$spec: ";
    }}

    if [ "''${GIT_MIRROR_FIREFOX_DOCS_REPO_SPEC:-}" = "$spec" ] && [ -n "''${GIT_MIRROR_FIREFOX_DOCS_LOCK_PATH:-}" ]; then
      lock_file="$GIT_MIRROR_FIREFOX_DOCS_LOCK_PATH"
      mkdir -p "$(dirname "$lock_file")"
      exec 9>"$lock_file"
      flock 9
    fi

    if [ "''${GIT_MIRROR_PYTHON_DOCS_REPO_SPEC:-}" = "$spec" ] && [ -n "''${GIT_MIRROR_PYTHON_DOCS_LOCK_PATH:-}" ]; then
      lock_file="$GIT_MIRROR_PYTHON_DOCS_LOCK_PATH"
      mkdir -p "$(dirname "$lock_file")"
      exec 8>"$lock_file"
      flock 8
    fi

    log "$spec: syncing"

    # Clone if missing
    if [ ! -d "$dir" ]; then
      # A clone killed during checkout would look like a mirror full of local
      # changes, so it only gets its name once it is complete.
      partial="$GIT_MIRROR_ROOT/.partial-''${dir##*/}"
      downloaded="$partial/.git/git-mirror-downloaded"
      if [ -e "$downloaded" ]; then
        # Left by a checkout that was killed. No other sync uses this directory.
        find "$partial/.git" \( -name '*.lock' -o -name packed-refs.new \) -type f -delete
        # The downloaded commit may be one that cannot be checked out.
        # Git flushes a fetched pack to the disk, but not loose objects.
        retry_git "fetch" git -C "$partial" -c maintenance.auto=false -c fetch.unpackLimit=1 fetch --prune origin || exit 1
        if git -C "$partial" update-ref HEAD '@{upstream}'; then
          # Without an index, the reset would keep files that upstream deleted since.
          git -C "$partial" clean -ffdxq || { log "$spec: clean failed"; exit 1; }
        else
          rm "$downloaded"
        fi
      fi
      if [ ! -e "$downloaded" ]; then
        retry_git "clone" clone_partial || exit 1
        # A power loss must not keep the mark and lose the download.
        sync -f "$partial" || { log "$spec: flush failed"; exit 1; }
        touch "$downloaded"
      fi
      # Separate, so that a failed smudge filter does not repeat the download.
      retry_git "checkout" git -C "$partial" reset -q --hard || exit 1
      chmod g+s "$partial" || { log "$spec: chmod failed"; exit 1; }
      # A power loss must not keep the new name and lose the files.
      sync -f "$partial" || { log "$spec: flush failed"; exit 1; }
      rm "$downloaded"
      mv -T "$partial" "$dir" || { log "$spec: rename failed"; exit 1; }
      run_maintenance
      log "$spec: cloned"
      exit 0
    fi

    [ -d "$dir/.git" ] || { log "$spec: not a git repo"; exit 1; }

    clear_stale_locks
    clear_stale_packs

    # Fetch's auto-maintenance detaches.
    retry_git "fetch" git -C "$dir" -c maintenance.auto=false remote update --prune || exit 1

    tracking=$(git -C "$dir" rev-parse --abbrev-ref '@{u}' 2>/dev/null) || \
      tracking="origin/$(git -C "$dir" remote show origin | awk '/HEAD branch/ {print $3}')"

    local_sha=$(git -C "$dir" rev-parse HEAD)
    remote_sha=$(git -C "$dir" rev-parse "$tracking")

    update_mark="$dir/.git/git-mirror-update"
    label=git-mirror
    if [ -e "$update_mark" ]; then
      # Counted apart: an update that keeps failing adds a stash on every sync.
      label=git-mirror-unfinished
      stage_unfinished_update || { log "$spec: cannot stage the files of an unfinished update"; exit 1; }
    fi

    dirty=$(git -C "$dir" status --porcelain --untracked-files=no)

    # Refuse before the stash or reset touches the worktree.
    if [ -n "$dirty" ] || [ "$local_sha" != "$remote_sha" ]; then
      python3 ${./_mirror-check-local-files.py} "$dir" "$remote_sha" || { log "$spec: local file check failed; refusing update"; exit 1; }
    fi

    if [ -n "$dirty" ]; then
      git -C "$dir" -c submodule.recurse=false stash push -m "$label: $(date -u +%Y%m%dT%H%M%SZ)" || { log "$spec: stash failed"; exit 1; }
      # Prune old stashes (reverse order to avoid index shifting)
      git -C "$dir" stash list | awk -F: -v label=" $label:" 'index($0, label) {print $1}' | tail -n +"$((max_backups + 1))" | \
        tac | xargs -r -I{} git -C "$dir" stash drop {} 2>/dev/null || true
    fi

    if [ "$local_sha" != "$remote_sha" ]; then
      # Backup diverging history
      if ! git -C "$dir" merge-base --is-ancestor HEAD "$tracking"; then
        backup="git-mirror/backup-$(date -u +%Y%m%dT%H%M%SZ)"
        git -C "$dir" branch "$backup" || { log "$spec: backup branch failed"; exit 1; }
        # A clock that stepped back would sort the new backup oldest.
        git -C "$dir" for-each-ref --sort=-refname --exclude="refs/heads/$backup" --format='%(refname:short)' \
          refs/heads/git-mirror/backup-* | tail -n +"$max_backups" | \
          xargs -r -I{} git -C "$dir" branch -D {} 2>/dev/null || true
      fi
      printf '%s\n' "$remote_sha" > "$update_mark"
      # A power loss must not keep the updated files and lose the mark.
      sync "$update_mark" "$dir/.git" || { log "$spec: flush failed"; exit 1; }
      git -C "$dir" -c submodule.recurse=false reset --keep "$remote_sha" || { log "$spec: update failed"; exit 1; }
    fi
    rm -f "$update_mark"

    run_maintenance
    log "$spec: up to date"
  '';
}
