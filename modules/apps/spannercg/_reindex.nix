{
  lib,
  pkgs,
  repositories,
  configFile,
  spannercgPackage,
  extractorRev,
  scipPythonPackage ? null,
}:
let
  manifest = pkgs.writeText "spannercg-reindex-repos.json" (builtins.toJSON repositories);
in
pkgs.writeShellApplication {
  name = "spannercg-reindex";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.git
    pkgs.gnugrep
    pkgs.jq
    pkgs.util-linux
    spannercgPackage
  ]
  ++ lib.optional (scipPythonPackage != null) scipPythonPackage;
  text = ''
    manifest=${lib.escapeShellArg (toString manifest)}
    config_file=${lib.escapeShellArg configFile}
    extractor_rev=${lib.escapeShellArg extractorRev}

    force=0
    allow_dirty=0
    dry_run=0
    only_repo=""

    usage() {
      cat <<'EOF'
    Usage: spannercg-reindex [options]

    Incrementally sync configured SpannerCG repositories with `sync --no-local-state`
    when the remote graph is healthy and HEAD descends from remote headSha. Fall back
    to `drop-repo` + `index --no-local-state` for `--force`, new or unhealthy graphs,
    non-fast-forward history, a changed spannercg.json, scipPython setting or SpannerCG
    revision, or recovery after an unverified run.

    Options:
      --force         Rebuild with `drop-repo` + `index --no-local-state` even when up to date
      --allow-dirty   Allow indexing repositories with uncommitted tracked changes
      --repo <name>   Process only one configured repository key
      --dry-run       Report planned actions without modifying Spanner
      -h, --help      Show this help message
    EOF
    }

    while [ "$#" -gt 0 ]; do
      case "$1" in
        --force)
          force=1
          ;;
        --allow-dirty)
          allow_dirty=1
          ;;
        --dry-run)
          dry_run=1
          ;;
        --repo)
          if [ "$#" -lt 2 ]; then
            echo "spannercg-reindex: --repo requires a repository key" >&2
            exit 2
          fi
          shift
          only_repo="$1"
          ;;
        -h | --help)
          usage
          exit 0
          ;;
        *)
          echo "spannercg-reindex: unknown option: $1" >&2
          usage >&2
          exit 2
          ;;
      esac
      shift
    done

    if [ -n "$only_repo" ] && ! jq -e --arg name "$only_repo" 'has($name)' "$manifest" >/dev/null; then
      echo "spannercg-reindex: unknown repository key: $only_repo" >&2
      exit 2
    fi

    state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/spannercg-reindex"
    mkdir -p "$state_dir"
    exec 9>"$state_dir/lock"
    if ! flock -n 9; then
      echo "spannercg-reindex: another run holds $state_dir/lock; skipping"
      exit 0
    fi

    work_base="''${RUNTIME_DIRECTORY:-''${TMPDIR:-''${XDG_RUNTIME_DIR:-/tmp}}}"
    work_dir=""
    cleanup() {
      if [ -n "$work_dir" ] && [ -d "$work_dir" ]; then
        rm -rf -- "$work_dir"
      fi
    }
    trap cleanup EXIT

    scip_edge_count() {
      local status_json="$1"
      jq -r '([.repo.quality.edgesByProvenance[]? | select(.provenance == "scip") | .count] | add) // 0' <<<"$status_json"
    }

    # A pull leaves submodule checkouts behind the recorded commit.
    tracked_clean() {
      git -C "$1" diff --quiet --ignore-submodules=all &&
        git -C "$1" diff --cached --quiet --ignore-submodules=all
    }

    process_repo() {
      local name="$1"
      local repo_path scip_python require_exclude_secrets
      local spanner_cfg repo_id head_sha repos_json repos_err
      local remote_exists remote_head status_json remote_status remote_nodes remote_scip
      local remote_healthy up_to_date mode action_past scip_file env_file unverified
      local index_inputs inputs_record inputs_current
      local post_json post_status post_head post_nodes post_scip
      local -a cmd_args

      repo_path="$(jq -er --arg name "$name" '.[$name].path' "$manifest")"
      scip_python="$(jq -r --arg name "$name" '.[$name].scipPython // false' "$manifest")"
      require_exclude_secrets="$(jq -r --arg name "$name" '.[$name].requireExcludeSecrets != false' "$manifest")"

      if [ ! -d "$repo_path" ]; then
        echo "spannercg-reindex: [$name] missing directory: $repo_path" >&2
        return 1
      fi
      if ! git -C "$repo_path" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        echo "spannercg-reindex: [$name] not a git work tree: $repo_path" >&2
        return 1
      fi

      spanner_cfg="$repo_path/spannercg.json"
      if [ ! -f "$spanner_cfg" ]; then
        echo "spannercg-reindex: [$name] missing $spanner_cfg" >&2
        return 1
      fi
      if ! repo_id="$(jq -er '.repoId | strings | select(length > 0)' "$spanner_cfg")"; then
        echo "spannercg-reindex: [$name] invalid or missing repoId in $spanner_cfg" >&2
        return 1
      fi
      if [ "$require_exclude_secrets" = "true" ] && ! jq -e '(.exclude // []) | index("secrets/") != null' "$spanner_cfg" >/dev/null; then
        echo "spannercg-reindex: [$name] refusing to index without \"secrets/\" in $spanner_cfg exclude list" >&2
        return 1
      fi

      head_sha="$(git -C "$repo_path" rev-parse HEAD)"

      if [ "$allow_dirty" -eq 0 ]; then
        if ! tracked_clean "$repo_path"; then
          echo "spannercg-reindex: [$name] tracked files are dirty; skipping $repo_id"
          return 0
        fi
      fi

      repos_err="$state_dir/repos.err"
      if ! repos_json="$(spannercg repos --json </dev/null 2>"$repos_err")"; then
        cat -- "$repos_err" >&2
        # A wiped Spanner Omni has no registry database until `index` creates it.
        if ! grep -q 'NOT_FOUND: Database not found' "$repos_err"; then
          echo "spannercg-reindex: [$name] failed to query Spanner backend via 'spannercg repos --json'" >&2
          return 1
        fi
        repos_json='[]'
      fi

      remote_exists="$(jq -r --arg id "$repo_id" 'any(.[]?; .repoId == $id)' <<<"$repos_json")"
      remote_head="$(jq -r --arg id "$repo_id" '([.[]? | select(.repoId == $id) | .headSha // ""][0]) // ""' <<<"$repos_json")"

      remote_status=""
      remote_nodes=0
      remote_scip=0
      if [ "$remote_exists" = "true" ]; then
        if ! status_json="$(spannercg status --repo "$repo_id" --json </dev/null)"; then
          echo "spannercg-reindex: [$name] failed to read status for $repo_id" >&2
          return 1
        fi
        remote_status="$(jq -r '.repo.status // ""' <<<"$status_json")"
        remote_nodes="$(jq -r '.repo.scale.nodes // 0' <<<"$status_json")"
        remote_scip="$(scip_edge_count "$status_json")"
      fi

      remote_healthy=0
      if [ "$remote_exists" = "true" ] &&
        [ "$remote_status" = "healthy" ] &&
        [ "$remote_nodes" -gt 0 ]; then
        if [ "$scip_python" != "true" ] || [ "$remote_scip" -gt 0 ]; then
          remote_healthy=1
        fi
      fi

      # Present while the graph may hold content other than its recorded commit.
      unverified="$state_dir/unverified-''${name//\//_}"
      # Settings of the last verified run that shape rows of unchanged files.
      inputs_record="$state_dir/inputs-''${name//\//_}"
      index_inputs="$(sha256sum <"$spanner_cfg")"
      index_inputs="$extractor_rev $scip_python ''${index_inputs%% *}"

      inputs_current=0
      if [ -f "$inputs_record" ] && [ "$(cat -- "$inputs_record")" = "$index_inputs" ]; then
        inputs_current=1
      fi

      up_to_date=0
      if [ ! -e "$unverified" ] && [ "$remote_healthy" -eq 1 ] && [ "$remote_head" = "$head_sha" ] &&
        [ "$inputs_current" -eq 1 ] && tracked_clean "$repo_path"; then
        up_to_date=1
      fi

      if [ "$up_to_date" -eq 1 ] && [ "$force" -eq 0 ]; then
        echo "spannercg-reindex: [$name] $repo_id @ ''${head_sha:0:8} is up to date (nodes=$remote_nodes, scip=$remote_scip)"
        return 0
      fi

      # `spannercg sync` refuses non-descendant commits, and an unverified marker
      # indicates a prior interrupted or dirty run that needs a clean full rebuild.
      # `sync` also keeps the rows of unchanged files, which changed inputs must reach.
      mode="rebuild"
      if [ "$force" -eq 0 ] &&
        [ ! -e "$unverified" ] &&
        [ "$remote_healthy" -eq 1 ] &&
        [ -n "$remote_head" ] &&
        [ "$inputs_current" -eq 1 ] &&
        git -C "$repo_path" merge-base --is-ancestor "$remote_head" "$head_sha" 2>/dev/null; then
        mode="sync"
      fi

      if [ "$dry_run" -eq 1 ]; then
        echo "spannercg-reindex: [$name] dry-run: would $mode $repo_id @ ''${head_sha:0:8} (remote_exists=$remote_exists, remote_head=''${remote_head:0:8}, remote_status=''${remote_status:-none}, nodes=$remote_nodes, scip=$remote_scip, scip_python=$scip_python)"
        return 0
      fi

      work_dir="$(mktemp -d "$work_base/spannercg-reindex.XXXXXX")"

      # Build the SCIP artifact before syncing or dropping the existing graph so a
      # SCIP indexing failure leaves the live index untouched.
      scip_file=""
      if [ "$scip_python" = "true" ]; then
        env_file="$work_dir/scip-empty-env.json"
        scip_file="$work_dir/python.scip"
        printf '[]\n' >"$env_file"
        # The default project version is HEAD, which would change every document on each commit.
        if ! scip-python index --project-version 0 --cwd "$repo_path" --project-name "$repo_id" --environment "$env_file" --output "$scip_file" || [ ! -s "$scip_file" ]; then
          echo "spannercg-reindex: [$name] scip-python indexing failed for $repo_id; keeping existing graph" >&2
          cleanup
          work_dir=""
          return 1
        fi
      fi

      if ! touch -- "$unverified"; then
        echo "spannercg-reindex: [$name] cannot write $unverified; keeping existing graph" >&2
        cleanup
        work_dir=""
        return 1
      fi

      # Keep "$repo_path" before Commander's variadic `--scip <paths...>`.
      cmd_args=("$repo_path" --no-local-state)
      if [ -n "$scip_file" ]; then
        cmd_args+=(--scip "$scip_file")
      fi

      if [ "$mode" = "sync" ]; then
        if ! spannercg sync "''${cmd_args[@]}" </dev/null; then
          echo "spannercg-reindex: [$name] failed to sync $repo_id" >&2
          cleanup
          work_dir=""
          return 1
        fi
      else
        if [ "$remote_exists" = "true" ]; then
          if ! spannercg drop-repo -y "$repo_id" </dev/null; then
            echo "spannercg-reindex: [$name] failed to drop $repo_id" >&2
            cleanup
            work_dir=""
            return 1
          fi
        fi

        if ! spannercg index "''${cmd_args[@]}" </dev/null; then
          echo "spannercg-reindex: [$name] failed to index $repo_id" >&2
          cleanup
          work_dir=""
          return 1
        fi
      fi

      cleanup
      work_dir=""

      if ! post_json="$(spannercg status --repo "$repo_id" --json </dev/null)"; then
        echo "spannercg-reindex: [$name] post-$mode status check failed for $repo_id" >&2
        return 1
      fi
      post_status="$(jq -r '.repo.status // ""' <<<"$post_json")"
      post_head="$(jq -r '.repo.freshness.headShaFull // ""' <<<"$post_json")"
      post_nodes="$(jq -r '.repo.scale.nodes // 0' <<<"$post_json")"
      post_scip="$(scip_edge_count "$post_json")"

      if [ "$post_status" != "healthy" ] || [ "$post_head" != "$head_sha" ] || [ "$post_nodes" -le 0 ]; then
        echo "spannercg-reindex: [$name] post-$mode verification failed for $repo_id (status=$post_status, head=$post_head, expected=$head_sha, nodes=$post_nodes)" >&2
        return 1
      fi
      if [ "$scip_python" = "true" ] && [ "$post_scip" -le 0 ]; then
        echo "spannercg-reindex: [$name] post-$mode verification failed for $repo_id (expected scip edges > 0, got $post_scip)" >&2
        return 1
      fi

      if ! printf '%s\n' "$index_inputs" >"$inputs_record"; then
        echo "spannercg-reindex: [$name] cannot write $inputs_record" >&2
        return 1
      fi

      if tracked_clean "$repo_path" && [ "$(git -C "$repo_path" rev-parse HEAD)" = "$head_sha" ]; then
        rm -f -- "$unverified"
      else
        echo "spannercg-reindex: [$name] checkout differs from ''${head_sha:0:8}; the next clean run rebuilds $repo_id"
      fi

      # Advance config.json mtime so long-lived `spannercg serve --mcp`
      # processes refresh attached handles via refreshConfigIfChanged().
      if [ -f "$config_file" ]; then
        touch -m -- "$config_file"
      fi

      action_past="rebuilt"
      if [ "$mode" = "sync" ]; then
        action_past="synced"
      fi
      echo "spannercg-reindex: [$name] $action_past $repo_id @ ''${head_sha:0:8} (nodes=$post_nodes, scip=$post_scip)"
      return 0
    }

    if [ -n "$only_repo" ]; then
      mapfile -t repo_names < <(printf '%s\n' "$only_repo")
    else
      mapfile -t repo_names < <(jq -r 'keys[]' "$manifest")
    fi

    failures=0
    for name in "''${repo_names[@]}"; do
      if ! process_repo "$name"; then
        failures=$((failures + 1))
      fi
    done

    if [ "$failures" -gt 0 ]; then
      echo "spannercg-reindex: $failures repository run(s) failed" >&2
      exit 1
    fi
  '';
}
