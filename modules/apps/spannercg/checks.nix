{
  config,
  lib,
  metaOwner,
  ...
}:
let
  agents = config.flake.lib.agents;
  owner = metaOwner.username;
in
{
  perSystem =
    { pkgs, ... }:
    let
      isSongbirdHost = pkgs.stdenv.hostPlatform.system == "x86_64-linux";
      songbirdCfg = config.flake.nixosConfigurations.songbird.config;
      songbirdHm = songbirdCfg.home-manager.users.${owner};

      promptDisabled = agents.systemPrompt.render { vars.spannercg = false; };
      promptEnabled = agents.systemPrompt.render { vars.spannercg = true; };

      evalChecksOk =
        assert lib.assertMsg (
          !(agents.skills.spannercg.enabledOn { programs.spannercg.extended.enable = false; })
        ) "spannercg skill must stay disabled when programs.spannercg.extended.enable is false";
        assert lib.assertMsg (
          !(lib.hasInfix "spannercg_explore" promptDisabled)
        ) "systemPrompt must omit spannercg_explore when vars.spannercg is false";
        assert lib.assertMsg (lib.hasInfix "spannercg_explore" promptEnabled)
          "systemPrompt must include spannercg_explore when vars.spannercg is true";
        if !isSongbirdHost then
          true
        else
          assert lib.assertMsg (agents.skills.spannercg.enabledOn songbirdCfg)
            "spannercg skill must be enabled on songbird";
          assert lib.assertMsg (
            songbirdHm.home.file ? ".gemini/config/skills/spannercg/SKILL.md"
          ) "songbird Antigravity config must install spannercg SKILL.md";
          assert lib.assertMsg (
            songbirdHm.home.file ? ".claude/skills/spannercg/SKILL.md"
          ) "songbird Claude Code config must install spannercg SKILL.md";
          assert lib.assertMsg (
            songbirdHm.xdg.configFile ? "codex/skills/spannercg"
          ) "songbird Codex config must install spannercg skill directory";
          assert lib.assertMsg (lib.hasInfix "spannercg_explore"
            songbirdHm.home.file.".gemini/config/AGENTS.md".text
          ) "songbird Antigravity AGENTS.md must include spannercg_explore rule";
          assert lib.assertMsg (lib.hasInfix "spannercg_explore"
            songbirdHm.home.file.".claude/CLAUDE.md".text
          ) "songbird Claude CLAUDE.md must include spannercg_explore rule";
          assert lib.assertMsg (lib.hasInfix "spannercg_explore"
            songbirdHm.xdg.configFile."codex/AGENTS.md".text
          ) "songbird Codex AGENTS.md must include spannercg_explore rule";
          assert lib.assertMsg (lib.elem "spannercg" (
            agents.mcp.clients.antigravity.autoApproved songbirdCfg
          )) "songbird Antigravity MCP config must auto-approve spannercg";
          assert lib.assertMsg (lib.elem "spannercg" (
            agents.mcp.clients.claude.autoApproved songbirdCfg
          )) "songbird Claude MCP config must auto-approve spannercg";
          assert lib.assertMsg (lib.elem "spannercg" (
            agents.mcp.clients.codex.autoApproved songbirdCfg
          )) "songbird Codex MCP config must auto-approve spannercg";
          assert lib.assertMsg (
            songbirdHm.systemd.user.services ? spannercg-reindex
          ) "songbird must define systemd.user.services.spannercg-reindex";
          assert lib.assertMsg (
            songbirdHm.systemd.user.timers ? spannercg-reindex
          ) "songbird must define systemd.user.timers.spannercg-reindex";
          assert lib.assertMsg (
            songbirdHm.systemd.user.paths ? spannercg-reindex
          ) "songbird must define systemd.user.paths.spannercg-reindex";
          true;

      stubSpannercg = pkgs.writeShellScriptBin "spannercg" ''
        set -euo pipefail
        printf 'spannercg %s\n' "$*" >>"$STUB_LOG"
        case "''${1:-}" in
          repos)
            if [ -n "''${STUB_REPOS_ERROR:-}" ]; then
              echo "repos failed: $STUB_REPOS_ERROR" >&2
              exit 1
            fi
            cat "$STUB_REPOS_JSON"
            ;;
          status)
            if [ -f "$STUB_STATE_DIR/indexed" ]; then
              cat "$STUB_POST_STATUS_JSON"
            else
              cat "$STUB_PRE_STATUS_JSON"
            fi
            ;;
          drop-repo)
            rm -f "$STUB_STATE_DIR/indexed"
            ;;
          sync)
            if [ "''${STUB_SYNC_FAIL:-0}" -ne 0 ]; then
              echo "simulated sync failure" >&2
              exit 1
            fi
            touch "$STUB_STATE_DIR/indexed"
            if [ -n "''${STUB_EDIT_DURING_INDEX:-}" ]; then
              printf 'print("edited")\n' >>"$STUB_EDIT_DURING_INDEX"
            fi
            ;;
          index)
            touch "$STUB_STATE_DIR/indexed"
            if [ -n "''${STUB_EDIT_DURING_INDEX:-}" ]; then
              printf 'print("edited")\n' >>"$STUB_EDIT_DURING_INDEX"
            fi
            ;;
          *)
            echo "unexpected spannercg call: $*" >&2
            exit 99
            ;;
        esac
      '';

      stubScipPython = pkgs.writeShellScriptBin "scip-python" ''
        set -euo pipefail
        printf 'scip-python %s\n' "$*" >>"$STUB_LOG"
        if [ "''${STUB_SCIP_FAIL:-0}" -ne 0 ]; then
          echo "simulated scip-python failure" >&2
          exit 1
        fi
        out=""
        while [ "$#" -gt 0 ]; do
          if [ "$1" = "--output" ]; then
            shift
            out="$1"
          fi
          shift
        done
        printf 'stub-scip-data\n' >"$out"
      '';

      mkReindexTestBin =
        {
          requireExcludeSecrets ? true,
          scipPython ? true,
        }:
        import ./_reindex.nix {
          inherit lib pkgs;
          configFile = "/tmp/spannercg-reindex-fixture/config.json";
          spannercgPackage = stubSpannercg;
          extractorRev = "fixture-rev";
          scipPythonPackage = stubScipPython;
          repositories.fixture = {
            path = "/tmp/spannercg-reindex-fixture/repo";
            inherit requireExcludeSecrets scipPython;
            watchGitHead = true;
          };
        };
    in
    {
      checks."spannercg/reindex" =
        assert evalChecksOk;
        pkgs.runCommandLocal "spannercg-reindex-check"
          {
            passthru.runtimeCheck = true;
            nativeBuildInputs = [
              pkgs.coreutils
              pkgs.git
              pkgs.gnugrep
              pkgs.jq
            ];
          }
          ''
            set -euo pipefail
            reindex=${lib.getExe (mkReindexTestBin { })}
            reindex_secrets_optional=${
              lib.getExe (mkReindexTestBin {
                requireExcludeSecrets = false;
              })
            }
            reindex_no_scip=${
              lib.getExe (mkReindexTestBin {
                scipPython = false;
              })
            }
            export XDG_STATE_HOME="$PWD/state"
            export TMPDIR="$PWD/tmp"
            mkdir -p "$TMPDIR"

            base="/tmp/spannercg-reindex-fixture"
            repo="$base/repo"
            cfg_file="$base/config.json"
            mkdir -p "$repo"
            printf '{}\n' >"$cfg_file"

            git -C "$repo" init -b main >/dev/null
            git -C "$repo" config user.email "test@example.invalid"
            git -C "$repo" config user.name "Test"
            cat >"$repo/spannercg.json" <<'EOF'
            {"repoId":"Bad3r/fixture","storeSource":true,"exclude":["secrets/"]}
            EOF
            printf 'print("hi")\n' >"$repo/app.py"
            git -C "$repo" add spannercg.json app.py
            git -C "$repo" commit -m "init" >/dev/null
            prev_sha="$(git -C "$repo" rev-parse HEAD)"
            printf 'print("two")\n' >>"$repo/app.py"
            git -C "$repo" add app.py
            git -C "$repo" commit -m "update" >/dev/null
            head_sha="$(git -C "$repo" rev-parse HEAD)"
            git -C "$repo" checkout -q -b diverged "$prev_sha"
            printf 'print("diverged")\n' >>"$repo/app.py"
            git -C "$repo" add app.py
            git -C "$repo" commit -m "diverged" >/dev/null
            diverged_sha="$(git -C "$repo" rev-parse HEAD)"
            git -C "$repo" tag diverged-ref "$diverged_sha"
            git -C "$repo" checkout -q main
            git -C "$repo" branch -q -D diverged

            write_status() {
              local file="$1" sha="$2" status="$3" nodes="$4" scip="$5"
              jq -n \
                --arg sha "$sha" \
                --arg status "$status" \
                --argjson nodes "$nodes" \
                --argjson scip "$scip" \
                '{
                  scope: "repo",
                  repo: {
                    status: $status,
                    freshness: { headShaFull: $sha },
                    scale: { nodes: $nodes },
                    quality: { edgesByProvenance: [{ provenance: "scip", count: $scip }] }
                  }
                }' >"$file"
            }

            write_repos() {
              local file="$1" exists="$2" sha="$3"
              if [ "$exists" = "true" ]; then
                jq -n --arg sha "$sha" '[{ repoId: "Bad3r/fixture", headSha: $sha }]' >"$file"
              else
                printf '[]\n' >"$file"
              fi
            }

            write_inputs() {
              local rev="$1" config_hash
              config_hash="$(sha256sum "$repo/spannercg.json" | cut -d ' ' -f 1)"
              printf '%s true %s\n' "$rev" "$config_hash" >"$XDG_STATE_HOME/spannercg-reindex/inputs-fixture"
            }

            fail() {
              echo "FAIL: $*" >&2
              if [ -f "''${STUB_LOG:-}" ]; then
                echo "--- STUB_LOG ---" >&2
                cat "$STUB_LOG" >&2
              fi
              exit 1
            }

            reset_case() {
              local case_name="$1"
              export XDG_STATE_HOME="$PWD/cases/$case_name/xdg-state"
              export STUB_STATE_DIR="$PWD/cases/$case_name/state"
              export STUB_LOG="$PWD/cases/$case_name/log"
              export STUB_REPOS_JSON="$PWD/cases/$case_name/repos.json"
              export STUB_PRE_STATUS_JSON="$PWD/cases/$case_name/pre-status.json"
              export STUB_POST_STATUS_JSON="$PWD/cases/$case_name/post-status.json"
              export STUB_SCIP_FAIL=0
              export STUB_SYNC_FAIL=0
              export STUB_EDIT_DURING_INDEX=""
              export STUB_REPOS_ERROR=""
              mkdir -p "$STUB_STATE_DIR" "$XDG_STATE_HOME/spannercg-reindex"
              write_inputs fixture-rev
              : >"$STUB_LOG"
            }

            # 1. Up-to-date skip
            reset_case up_to_date
            write_repos "$STUB_REPOS_JSON" true "$head_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$head_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$head_sha" healthy 100 10
            "$reindex" || fail "up_to_date exited non-zero"
            grep -qE '^(scip-python|spannercg (drop-repo|index|sync))' "$STUB_LOG" && fail "up_to_date ran mutation"

            # 2. Dirty tracked file skip
            reset_case dirty
            write_repos "$STUB_REPOS_JSON" true "$prev_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$prev_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$head_sha" healthy 100 10
            printf 'print("dirty")\n' >>"$repo/app.py"
            "$reindex" || fail "dirty exited non-zero"
            git -C "$repo" checkout -- app.py
            grep -qE '^(scip-python|spannercg (drop-repo|index|sync))' "$STUB_LOG" && fail "dirty ran mutation"

            # 3. Missing secrets/ exclude refuses without mutating
            reset_case missing_secrets
            write_repos "$STUB_REPOS_JSON" true "$prev_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$prev_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$head_sha" healthy 100 10
            cp "$repo/spannercg.json" "$PWD/spannercg.json.bak"
            printf '{"repoId":"Bad3r/fixture","storeSource":true,"exclude":[]}\n' >"$repo/spannercg.json"
            if "$reindex"; then
              mv "$PWD/spannercg.json.bak" "$repo/spannercg.json"
              fail "missing_secrets unexpectedly succeeded"
            fi
            "$reindex_secrets_optional" --allow-dirty --dry-run || fail "requireExcludeSecrets = false still refused"
            mv "$PWD/spannercg.json.bak" "$repo/spannercg.json"
            grep -qE '^(scip-python|spannercg (drop-repo|index|sync))' "$STUB_LOG" && fail "missing_secrets ran mutation"

            # 4. scip-python failure before mutation keeps existing graph intact
            reset_case scip_fail
            export STUB_SCIP_FAIL=1
            write_repos "$STUB_REPOS_JSON" true "$prev_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$prev_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$head_sha" healthy 100 10
            if "$reindex"; then
              fail "scip_fail unexpectedly succeeded"
            fi
            grep -qE '^spannercg (drop-repo|index|sync)' "$STUB_LOG" && fail "scip_fail ran spannercg mutation"
            [ ! -e "$XDG_STATE_HOME/spannercg-reindex/unverified-fixture" ] || fail "scip_fail created unverified marker"

            # 5. Incremental sync on healthy fast-forward: scip-python -> sync <path> --no-local-state --scip <file>, mtime advances
            reset_case incremental_sync
            write_repos "$STUB_REPOS_JSON" true "$prev_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$prev_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$head_sha" healthy 120 15
            touch -d '2020-01-01 00:00:00 UTC' "$cfg_file"
            before_mtime="$(stat -c %Y "$cfg_file")"
            sync_out="$("$reindex")" || fail "incremental_sync exited non-zero"
            after_mtime="$(stat -c %Y "$cfg_file")"
            [ "$after_mtime" -gt "$before_mtime" ] || fail "incremental_sync did not advance config.json mtime ($before_mtime -> $after_mtime)"
            printf '%s\n' "$sync_out" | grep -q 'synced Bad3r/fixture' || fail "incremental_sync did not report synced"
            scip_line="$(grep -n '^scip-python index ' "$STUB_LOG" | head -n1 | cut -d: -f1)"
            sync_line="$(grep -n "^spannercg sync $repo --no-local-state --scip " "$STUB_LOG" | head -n1 | cut -d: -f1)"
            grep -q '^scip-python index .*--project-version 0 ' "$STUB_LOG" || fail "incremental_sync left the SCIP project version tied to HEAD"
            [ -n "$scip_line" ] && [ -n "$sync_line" ] || fail "incremental_sync missing expected call order"
            [ "$scip_line" -lt "$sync_line" ] || fail "incremental_sync order wrong: scip=$scip_line sync=$sync_line"
            grep -qE '^spannercg (drop-repo|index)' "$STUB_LOG" && fail "incremental_sync unexpectedly ran drop-repo or index"

            # 6. --dry-run reports planned mode and exits 0 without mutations
            reset_case dry_run
            write_repos "$STUB_REPOS_JSON" true "$prev_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$prev_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$head_sha" healthy 120 15
            dry_sync_out="$("$reindex" --dry-run)" || fail "dry_run sync exited non-zero"
            printf '%s\n' "$dry_sync_out" | grep -q 'dry-run: would sync' || fail "dry_run did not report would sync"
            dry_force_out="$("$reindex" --dry-run --force)" || fail "dry_run force exited non-zero"
            printf '%s\n' "$dry_force_out" | grep -q 'dry-run: would rebuild' || fail "dry_run --force did not report would rebuild"
            grep -qE '^(scip-python|spannercg (drop-repo|index|sync))' "$STUB_LOG" && fail "dry_run ran mutation"

            # 7. --force rebuilds even when up to date
            reset_case force
            write_repos "$STUB_REPOS_JSON" true "$head_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$head_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$head_sha" healthy 100 10
            "$reindex" --force || fail "force exited non-zero"
            scip_line="$(grep -n '^scip-python index ' "$STUB_LOG" | head -n1 | cut -d: -f1)"
            drop_line="$(grep -n '^spannercg drop-repo -y Bad3r/fixture$' "$STUB_LOG" | head -n1 | cut -d: -f1)"
            index_line="$(grep -n "^spannercg index $repo --no-local-state --scip " "$STUB_LOG" | head -n1 | cut -d: -f1)"
            [ -n "$scip_line" ] && [ -n "$drop_line" ] && [ -n "$index_line" ] || fail "force missing expected call order"
            [ "$scip_line" -lt "$drop_line" ] && [ "$drop_line" -lt "$index_line" ] || fail "force order wrong: scip=$scip_line drop=$drop_line index=$index_line"
            grep -q '^spannercg sync' "$STUB_LOG" && fail "force unexpectedly ran sync"

            # 8. Brand-new repo skips drop-repo and sync
            reset_case new_repo
            write_repos "$STUB_REPOS_JSON" false ""
            write_status "$STUB_PRE_STATUS_JSON" "" none 0 0
            write_status "$STUB_POST_STATUS_JSON" "$head_sha" healthy 120 15
            "$reindex" || fail "new_repo exited non-zero"
            grep -qE '^spannercg (drop-repo|sync)' "$STUB_LOG" && fail "new_repo unexpectedly called drop-repo or sync"
            grep -q '^scip-python index ' "$STUB_LOG" || fail "new_repo did not run scip-python"
            grep -q "^spannercg index $repo --no-local-state --scip " "$STUB_LOG" || fail "new_repo did not run index"

            # 9. An edit during sync leaves unverified marker so the next clean run rebuilds once
            reset_case edit_during_sync
            write_repos "$STUB_REPOS_JSON" true "$prev_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$prev_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$head_sha" healthy 120 15
            export STUB_EDIT_DURING_INDEX="$repo/app.py"
            "$reindex" || fail "edit_during_sync exited non-zero"
            export STUB_EDIT_DURING_INDEX=""
            [ -e "$XDG_STATE_HOME/spannercg-reindex/unverified-fixture" ] || fail "edit_during_sync did not keep unverified marker"
            git -C "$repo" checkout -- app.py
            write_repos "$STUB_REPOS_JSON" true "$head_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$head_sha" healthy 120 15
            "$reindex" || fail "edit_during_sync retry exited non-zero"
            [ ! -e "$XDG_STATE_HOME/spannercg-reindex/unverified-fixture" ] || fail "edit_during_sync retry did not clear unverified marker"
            "$reindex" || fail "edit_during_sync third run exited non-zero"
            [ "$(grep -c '^spannercg sync ' "$STUB_LOG")" -eq 1 ] || fail "edit_during_sync expected exactly one sync"
            [ "$(grep -c '^spannercg drop-repo ' "$STUB_LOG")" -eq 1 ] || fail "edit_during_sync expected exactly one drop-repo"
            [ "$(grep -c '^spannercg index ' "$STUB_LOG")" -eq 1 ] || fail "edit_during_sync expected exactly one index"

            # 10. A wiped backend is indexed from scratch; an unreachable one is an error
            reset_case wiped_backend
            write_status "$STUB_POST_STATUS_JSON" "$head_sha" healthy 120 15
            export STUB_REPOS_ERROR="5 NOT_FOUND: Database not found: instances/default/databases/codegraph-registry"
            "$reindex" || fail "wiped_backend exited non-zero"
            grep -q "^spannercg index $repo --no-local-state --scip " "$STUB_LOG" || fail "wiped_backend did not run index"
            reset_case unreachable_backend
            export STUB_REPOS_ERROR="Could not connect to local Spanner Omni (ECONNREFUSED)"
            if "$reindex"; then
              fail "unreachable_backend unexpectedly succeeded"
            fi
            grep -qE '^(scip-python|spannercg (drop-repo|index|sync))' "$STUB_LOG" && fail "unreachable_backend ran mutation"

            # 11. A submodule checkout that differs from the recorded commit is not a dirty tree
            reset_case submodule_mismatch
            git -C "$repo" init -b main sub >/dev/null
            git -C "$repo/sub" config user.email "test@example.invalid"
            git -C "$repo/sub" config user.name "Test"
            git -C "$repo/sub" commit --allow-empty -m "one" >/dev/null
            git -C "$repo" add sub
            git -C "$repo" commit -m "add sub" >/dev/null
            git -C "$repo/sub" commit --allow-empty -m "two" >/dev/null
            git -C "$repo" diff --quiet && fail "submodule_mismatch fixture has no mismatch"
            sub_sha="$(git -C "$repo" rev-parse HEAD)"
            write_repos "$STUB_REPOS_JSON" true "$head_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$head_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$sub_sha" healthy 120 15
            "$reindex" || fail "submodule_mismatch exited non-zero"
            grep -q "^spannercg sync $repo --no-local-state --scip " "$STUB_LOG" || fail "submodule_mismatch did not run sync"
            grep -qE '^spannercg (drop-repo|index)' "$STUB_LOG" && fail "submodule_mismatch unexpectedly ran drop-repo or index"

            # 12. Non-ancestor remote head triggers full rebuild
            reset_case non_ancestor_rebuilds
            write_repos "$STUB_REPOS_JSON" true "$diverged_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$diverged_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$sub_sha" healthy 120 15
            "$reindex" || fail "non_ancestor_rebuilds exited non-zero"
            grep -q '^spannercg drop-repo -y Bad3r/fixture$' "$STUB_LOG" || fail "non_ancestor_rebuilds did not drop"
            grep -q "^spannercg index $repo --no-local-state --scip " "$STUB_LOG" || fail "non_ancestor_rebuilds did not index"
            grep -q '^spannercg sync' "$STUB_LOG" && fail "non_ancestor_rebuilds unexpectedly ran sync"

            # 13. Unhealthy or SCIP-missing remote graph triggers full rebuild
            reset_case unhealthy_rebuilds
            write_repos "$STUB_REPOS_JSON" true "$head_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$head_sha" degraded 100 10
            write_status "$STUB_POST_STATUS_JSON" "$sub_sha" healthy 120 15
            "$reindex" || fail "unhealthy_rebuilds exited non-zero"
            grep -q '^spannercg drop-repo -y Bad3r/fixture$' "$STUB_LOG" || fail "unhealthy_rebuilds did not drop"
            grep -q "^spannercg index $repo --no-local-state --scip " "$STUB_LOG" || fail "unhealthy_rebuilds did not index"
            grep -q '^spannercg sync' "$STUB_LOG" && fail "unhealthy_rebuilds unexpectedly ran sync"

            reset_case missing_scip_rebuilds
            write_repos "$STUB_REPOS_JSON" true "$head_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$head_sha" healthy 100 0
            write_status "$STUB_POST_STATUS_JSON" "$sub_sha" healthy 120 15
            "$reindex" || fail "missing_scip_rebuilds exited non-zero"
            grep -q '^spannercg drop-repo -y Bad3r/fixture$' "$STUB_LOG" || fail "missing_scip_rebuilds did not drop"
            grep -q "^spannercg index $repo --no-local-state --scip " "$STUB_LOG" || fail "missing_scip_rebuilds did not index"
            grep -q '^spannercg sync' "$STUB_LOG" && fail "missing_scip_rebuilds unexpectedly ran sync"

            # 14. Failed sync leaves unverified marker so the next run recovers with a rebuild
            reset_case sync_failure_recovers_with_rebuild
            write_repos "$STUB_REPOS_JSON" true "$head_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$head_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$sub_sha" healthy 120 15
            export STUB_SYNC_FAIL=1
            if "$reindex"; then
              fail "sync_failure_recovers_with_rebuild unexpectedly succeeded on failed sync"
            fi
            grep -q "^spannercg sync $repo --no-local-state --scip " "$STUB_LOG" || fail "sync_failure_recovers_with_rebuild did not attempt sync"
            grep -qE '^spannercg (drop-repo|index)' "$STUB_LOG" && fail "sync_failure_recovers_with_rebuild fell back inside same run"
            [ -e "$XDG_STATE_HOME/spannercg-reindex/unverified-fixture" ] || fail "sync_failure_recovers_with_rebuild did not keep unverified marker"
            export STUB_SYNC_FAIL=0
            "$reindex" || fail "sync_failure_recovers_with_rebuild recovery run exited non-zero"
            grep -q '^spannercg drop-repo -y Bad3r/fixture$' "$STUB_LOG" || fail "sync_failure_recovers_with_rebuild recovery did not drop"
            grep -q "^spannercg index $repo --no-local-state --scip " "$STUB_LOG" || fail "sync_failure_recovers_with_rebuild recovery did not index"
            [ ! -e "$XDG_STATE_HOME/spannercg-reindex/unverified-fixture" ] || fail "sync_failure_recovers_with_rebuild recovery did not clear unverified marker"

            # 15. A missing or different extractor revision rebuilds once, then syncs again
            for recorded in "" older-rev; do
              reset_case "extractor_changed_''${recorded:-missing}"
              rm -f "$XDG_STATE_HOME/spannercg-reindex/inputs-fixture"
              if [ -n "$recorded" ]; then
                write_inputs "$recorded"
              fi
              write_repos "$STUB_REPOS_JSON" true "$head_sha"
              write_status "$STUB_PRE_STATUS_JSON" "$head_sha" healthy 100 10
              write_status "$STUB_POST_STATUS_JSON" "$sub_sha" healthy 120 15
              "$reindex" || fail "extractor_changed exited non-zero"
              grep -q '^spannercg drop-repo -y Bad3r/fixture$' "$STUB_LOG" || fail "extractor_changed did not drop"
              grep -q '^spannercg sync' "$STUB_LOG" && fail "extractor_changed unexpectedly ran sync"
              "$reindex" || fail "extractor_changed second run exited non-zero"
              grep -q '^spannercg sync' "$STUB_LOG" || fail "extractor_changed did not return to sync"
            done

            reset_case extractor_changed_same_head
            write_inputs older-rev
            write_repos "$STUB_REPOS_JSON" true "$sub_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$sub_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$sub_sha" healthy 120 15
            "$reindex" || fail "extractor_changed_same_head exited non-zero"
            "$reindex" || fail "extractor_changed_same_head second run exited non-zero"
            [ "$(grep -c '^spannercg drop-repo ' "$STUB_LOG")" -eq 1 ] || fail "extractor_changed_same_head expected exactly one drop-repo"
            [ "$(grep -c '^spannercg index ' "$STUB_LOG")" -eq 1 ] || fail "extractor_changed_same_head expected exactly one index"
            grep -q '^spannercg sync' "$STUB_LOG" && fail "extractor_changed_same_head unexpectedly ran sync"

            # 16. --allow-dirty indexes uncommitted edits even when HEAD is already indexed
            reset_case allow_dirty_same_head
            write_repos "$STUB_REPOS_JSON" true "$sub_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$sub_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$sub_sha" healthy 120 15
            printf 'print("dirty")\n' >>"$repo/app.py"
            "$reindex" --allow-dirty || fail "allow_dirty_same_head exited non-zero"
            git -C "$repo" checkout -- app.py
            grep -q '^spannercg sync' "$STUB_LOG" || fail "allow_dirty_same_head skipped the edits"
            [ -e "$XDG_STATE_HOME/spannercg-reindex/unverified-fixture" ] || fail "allow_dirty_same_head did not keep unverified marker"

            # 17. A committed spannercg.json change triggers full rebuild
            reset_case config_change_rebuilds
            printf '{"repoId":"Bad3r/fixture","storeSource":false,"exclude":["secrets/"]}\n' >"$repo/spannercg.json"
            git -C "$repo" commit -m "config" -- spannercg.json >/dev/null
            config_sha="$(git -C "$repo" rev-parse HEAD)"
            write_repos "$STUB_REPOS_JSON" true "$sub_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$sub_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$config_sha" healthy 120 15
            "$reindex" || fail "config_change_rebuilds exited non-zero"
            grep -q '^spannercg drop-repo -y Bad3r/fixture$' "$STUB_LOG" || fail "config_change_rebuilds did not drop"
            grep -q '^spannercg sync' "$STUB_LOG" && fail "config_change_rebuilds unexpectedly ran sync"

            # 18. Turning scipPython off rebuilds once without SCIP data
            reset_case scip_disabled_rebuilds
            write_repos "$STUB_REPOS_JSON" true "$sub_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$sub_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$config_sha" healthy 120 0
            "$reindex_no_scip" || fail "scip_disabled_rebuilds exited non-zero"
            grep -q '^spannercg drop-repo -y Bad3r/fixture$' "$STUB_LOG" || fail "scip_disabled_rebuilds did not drop"
            grep -q "^spannercg index $repo --no-local-state$" "$STUB_LOG" || fail "scip_disabled_rebuilds did not index without SCIP"
            grep -qE '^(scip-python|spannercg sync)' "$STUB_LOG" && fail "scip_disabled_rebuilds ran scip-python or sync"
            "$reindex_no_scip" || fail "scip_disabled_rebuilds second run exited non-zero"
            grep -q "^spannercg sync $repo --no-local-state$" "$STUB_LOG" || fail "scip_disabled_rebuilds did not return to sync"

            # 19. An edit to an untracked spannercg.json rebuilds once
            git -C "$repo" rm -q --cached spannercg.json
            git -C "$repo" commit -m "untrack config" >/dev/null
            untracked_sha="$(git -C "$repo" rev-parse HEAD)"
            reset_case untracked_config_rebuilds
            printf '{"repoId":"Bad3r/fixture","storeSource":true,"exclude":["secrets/"]}\n' >"$repo/spannercg.json"
            write_repos "$STUB_REPOS_JSON" true "$untracked_sha"
            write_status "$STUB_PRE_STATUS_JSON" "$untracked_sha" healthy 100 10
            write_status "$STUB_POST_STATUS_JSON" "$untracked_sha" healthy 120 15
            "$reindex" || fail "untracked_config_rebuilds exited non-zero"
            "$reindex" || fail "untracked_config_rebuilds second run exited non-zero"
            [ "$(grep -c '^spannercg index ' "$STUB_LOG")" -eq 1 ] || fail "untracked_config_rebuilds expected exactly one index"
            grep -q '^spannercg sync' "$STUB_LOG" && fail "untracked_config_rebuilds unexpectedly ran sync"

            touch "$out"
          '';
    };
}
