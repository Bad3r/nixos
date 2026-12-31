{
  lib,
  pkgs,
  firefoxDocs,
  mirrorRoot,
  stampName,
}:

pkgs.writeShellApplication {
  name = "git-mirror-build-firefox-docs";
  runtimeInputs = with pkgs; [
    bash
    binutils
    coreutils
    findutils
    git
    gnugrep
    gnused
    nodejs
    patch
    python3
    util-linux
    which
  ];
  text = ''
    repo_path=${lib.escapeShellArg firefoxDocs.repoPath}
    output_root=${lib.escapeShellArg firefoxDocs.outputRoot}
    format_name=${lib.escapeShellArg firefoxDocs.format}
    max_revisions=${lib.escapeShellArg (toString firefoxDocs.maxRevisions)}
    lock_file=${lib.escapeShellArg firefoxDocs.lockPath}
    mirror_root=${lib.escapeShellArg mirrorRoot}
    stamp_name=${lib.escapeShellArg stampName}
    linkcheck=${lib.boolToString firefoxDocs.linkcheck}
    archive=${lib.boolToString firefoxDocs.archive}
    disable_warnings_check=${lib.boolToString firefoxDocs.disableWarningsCheck}
    verbose=${lib.boolToString firefoxDocs.verbose}
    no_autodoc=${lib.boolToString firefoxDocs.noAutodoc}
    jobs=${lib.optionalString (firefoxDocs.jobs != null) (toString firefoxDocs.jobs)}
    docs_path=${lib.optionalString (firefoxDocs.path != null) (lib.escapeShellArg firefoxDocs.path)}
    build_inputs=${
      lib.escapeShellArg (
        builtins.toJSON {
          inherit (firefoxDocs)
            archive
            disableWarningsCheck
            format
            jobs
            linkcheck
            noAutodoc
            path
            verbose
            ;
        }
      )
    }

  ''
  + builtins.readFile ./_mirror-root-guard.sh
  + ''
    set -euo pipefail

    log() { printf '%s firefox-docs: %s\n' "$(date -Is)" "$*" >&2; }

    has_docs_output() {
      [ -d "$1" ] && [ -n "$(find "$1" -mindepth 1 -maxdepth 1 -print -quit)" ]
    }

    prune_artifacts() {
      prune_root="$1"
      label="$2"

      [ -d "$prune_root" ] || return 0

      find "$prune_root" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\0' |
        sort -z -nr |
        tail -z -n +"$((max_revisions + 1))" |
        while IFS= read -r -d "" entry; do
          old_path=''${entry#* }
          log "pruning old Firefox docs $label: $old_path"
          find "$old_path" -depth -mindepth 1 -delete
          rmdir "$old_path"
        done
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
      prune_artifacts "$output_root/revisions" "revision"
      prune_artifacts "$output_root/linkcheck" "linkcheck"
      log "skipping; docs for $sha ($format_name) are already current"
      exit 0
    fi

    mkdir -p "$output_root/revisions" "$output_root/state" "$output_root/cache"

    args=(
      doc
      --format "$format_name"
      --outdir "$revision_root"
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
        ./mach "''${args[@]}"
    )

    if [ "$linkcheck" = true ]; then
      linkcheck_args=(
        doc
        --outdir "$linkcheck_root"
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
          ./mach "''${linkcheck_args[@]}"
      )
    fi

    if ! has_docs_output "$savedir"; then
      log "expected $savedir to contain generated docs"
      exit 1
    fi

    dirty_after=$(git -C "$repo_path" status --porcelain --untracked-files=no)
    if [ -n "$dirty_after" ]; then
      log "warning: Firefox checkout has tracked edits after building docs; git-mirror will stash them during the next sync"
      printf '%s\n' "$dirty_after" >&2
    fi

    tmp_link="$output_root/current.tmp"
    ln -sfnT "$savedir" "$tmp_link"
    mv -Tf "$tmp_link" "$output_root/current"

    printf '%s\n' "$build_marker" > "$marker.tmp"
    mv -Tf "$marker.tmp" "$marker"

    touch "$revision_root"
    if [ "$linkcheck" = true ]; then
      touch "$linkcheck_root"
    fi
    prune_artifacts "$output_root/revisions" "revision"
    prune_artifacts "$output_root/linkcheck" "linkcheck"

    log "published $output_root/current"
  '';
}
