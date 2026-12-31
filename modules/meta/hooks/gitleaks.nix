{ rootPath, ... }:
{
  perSystem =
    {
      lib,
      pkgs,
      ...
    }:
    let
      isBinary = pkgs.writeText "gitleaks-is-binary.py" ''
        import sys

        with open(sys.argv[1], "rb") as source:
            print("binary" if b"\0" in source.read(8000) else "text")
      '';

      # Listed from the tree rather than restated: gitleaks-guards.nix lists
      # the same configs for its managed-config contract, and
      # gitleaks-allowlist-scope.nix derives managedGitleaksFiles the same
      # way. A third managed config left out of a hand-typed copy here would
      # never be checked for presence; for a gitlink pass, which never
      # executes in CI, its absence would produce no error and no diagnostic,
      # so the run would stay green with the config that governs that pass
      # gone from the tree.
      managedConfigNames = map (n: ".gitleaks/${n}") (
        lib.filter (lib.hasSuffix ".toml") (lib.attrNames (builtins.readDir (rootPath + "/.gitleaks")))
      );
    in
    {
      packages.hook-gitleaks = pkgs.writeShellApplication {
        name = "hook-gitleaks";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gitleaks
          pkgs.git
          pkgs.python3
        ];
        text = # bash
          ''
            set -euo pipefail

            changed=0
            case "$#:$*" in
              0:) ;;
              1:--changed) changed=1 ;;
              *) echo "usage: hook-gitleaks [--changed]" >&2; exit 2 ;;
            esac

            root=$(
              unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR \
                GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
                GIT_INDEX_FILE
              git rev-parse --show-toplevel
            )
            cd "$root"

            is_binary() {
              local classification
              classification=$(python3 ${isBinary} "$1") || exit 1
              [ "$classification" = binary ]
            }

            # --ignore-gitleaks-allow: without it a trailing `gitleaks:allow`
            # comment on the leaking line drops that finding with no config edit
            # and no fingerprint, which sits outside every field
            # gitleaks-allowlist-scope pins and outside the baselines. Unused in
            # this repo, so disabling it costs nothing.
            common=(--no-banner --redact --ignore-gitleaks-allow)

            # Every field gitleaks-allowlist-scope pins is a field of this file,
            # so scanning without it silently drops the whole reviewed ruleset:
            # both passes fall back to gitleaks' built-in defaults and still end
            # in "no leaks found" and exit 0. Dropping --config is also the one
            # condition under which gitleaks resolves a config per source, so
            # secrets/.gitleaks.toml would govern the submodule pass: verified
            # on 8.30.1 that a source-directory .gitleaks.toml suppresses a
            # finding the defaults report. That is a ruleset in the private
            # repository deciding what the public one reports, the same reach
            # the .gitleaksignore guard below refuses. Git tracks this
            # file, so its absence is a broken checkout, never a state to scan.
            # Two configs, because the KV allowlist in .gitleaks/secrets.toml
            # must reach neither the superproject pass nor any gitlink pass
            # outside private_config_gitlinks.
            for config_file in ${lib.escapeShellArgs managedConfigNames}; do
              if [ ! -f "$config_file" ]; then
                echo "hook-gitleaks: $config_file is missing, so the ruleset gitleaks-allowlist-scope pins is not in effect and gitleaks would fall back to its built-in defaults and to per-source config discovery; restore it from git instead of scanning unreviewed" >&2
                exit 1
              fi
            done

            # Derived from each repository's index rather than naming secrets/.
            # A second gitlink was scanned by neither pass, its .gitleaksignore
            # was not refused, and the run still printed "no leaks found" and
            # exited 0. Recurse through checked-out gitlinks so the same coverage
            # rules apply to nested repositories.
            tab=$'\t'
            submodules=()
            git_in_repo() {
              local repo=$1
              shift
              (
                unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR \
                  GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
                  GIT_INDEX_FILE
                git -C "$repo" "$@"
              )
            }
            append_submodules() {
              local repo=$1
              local prefix=$2
              local entry path full_path last_index
              local -a index_entries=()

              # Validate the read whose output is consumed, not a separate
              # probe: the exit status of the process substitution is invisible
              # to set -e and mapfile succeeds on empty input, so a failure of
              # this invocation would leave the repository's gitlinks empty and
              # the run would report every repository below it clean without
              # scanning or warning about any of them. An index entry always
              # begins with a six-digit mode, so the sentinel cannot collide.
              mapfile -d "" -t index_entries < <(
                git_in_repo "$repo" ls-files -s -z && printf 'ok\0'
              )
              if [ "''${#index_entries[@]}" -eq 0 ]; then
                echo "hook-gitleaks: cannot read the index of $repo; refusing to scan, since an unreadable index leaves its gitlinks unenumerated and every repository below it unscanned" >&2
                exit 1
              fi
              last_index=$((''${#index_entries[@]} - 1))
              if [ "''${index_entries[$last_index]}" != "ok" ]; then
                echo "hook-gitleaks: cannot read the index of $repo; refusing to scan, since an unreadable index leaves its gitlinks unenumerated and every repository below it unscanned" >&2
                exit 1
              fi
              unset "index_entries[$last_index]"
              for entry in "''${index_entries[@]}"; do
                case "$entry" in
                  "160000 "*)
                    path="''${entry#*"$tab"}"
                    if [ -n "$prefix" ]; then
                      full_path="$prefix/$path"
                    else
                      full_path="$path"
                    fi
                    submodules+=("$full_path")
                    if [ -e "$full_path/.git" ]; then
                      append_submodules "$full_path" "$full_path"
                    fi
                    ;;
                esac
              done
            }
            append_submodules . ""

            # git ls-files -s lists a conflicted gitlink once per merge
            # stage (1, 2 and 3), all with mode 160000, and git push is not
            # blocked by an unresolved index, so a pointer conflict on a
            # submodule would otherwise append the same path three times
            # above and scan and announce that repository three times in
            # one pre-push run. Matching stage 0 only was tried and
            # reverted: verified against a real modify/delete conflict that
            # the side which deleted the path carries no entry at its own
            # stage at all (stage 2 absent here, "ours" having deleted it),
            # so no single stage number is guaranteed present across every
            # conflict shape, and requiring one can drop a conflicted
            # gitlink from submodules entirely, the silent-skip this hook
            # exists to refuse elsewhere. Deduplicating after collection
            # scans it exactly once regardless of how many stages named it,
            # since only the path, never the recorded mode or object id, is
            # read from an entry above.
            #
            # In place, not through printf/awk: a newline is as legal in a
            # git path as the non-ASCII, space-containing and dash-prefixed
            # names fixtures 17 and 23 already cover, and round-tripping
            # through newline-delimited text split one such gitlink into two
            # entries that exist on neither disk nor index, so the real one
            # was scanned by nothing while the run printed two spurious
            # "not checked out" warnings and exited 0. A subprocess
            # pipeline behind mapfile also fails silently: mapfile succeeds
            # on empty input regardless of the process substitution's exit
            # status, verified directly (mapfile -t a < <(true | false)
            # leaves a empty and does not trip set -e), and awk was not in
            # runtimeInputs, so it depended on the ambient PATH besides.
            # ''${var+set} tests key presence rather than truthiness, which
            # stays correct for a path whose content would otherwise be
            # mistaken for an array-index expression.
            if [ "''${#submodules[@]}" -gt 0 ]; then
              declare -A submodule_seen=()
              deduped_submodules=()
              for candidate in "''${submodules[@]}"; do
                if [ -z "''${submodule_seen[$candidate]+set}" ]; then
                  submodule_seen[$candidate]=1
                  deduped_submodules+=("$candidate")
                fi
              done
              submodules=("''${deduped_submodules[@]}")
            fi

            # Only this private gitlink owns the operational note covered by
            # .gitleaks/secrets.toml. Every other gitlink gets the superproject's
            # config, .gitleaks/default.toml, so a future repository cannot
            # inherit the private KV suppression by appearing in the index.
            private_config_gitlinks=(secrets)

            # writeShellApplication prepends set -e, so without collecting the
            # statuses the first pass to report a finding aborts the script and
            # the rest never run: a tree with both a superproject and a submodule
            # finding would take one push attempt per pass, each showing a third
            # of the problem.
            status=0

            # .gitleaksignore is read from the repo root automatically and
            # suppresses by fingerprint exactly like the baselines below, but
            # with no flag and no review. Refuse to scan at all rather than
            # report a result it has already filtered: unlike gitleaks:allow,
            # which --ignore-gitleaks-allow neutralises above, this channel
            # cannot be turned off. On 8.30.1 the repo-root file is honoured even
            # with --gitleaks-ignore-path pointed at an empty or nonexistent
            # directory, so continuing would print "no leaks found" for the very
            # findings the file hid.
            # Both roots, because discovery is source-relative rather than
            # flag-driven: a .gitleaksignore inside the scanned directory is
            # honoured, so secrets/.gitleaksignore would filter the submodule
            # pass while a root-only guard saw nothing. That is the private
            # repository, and it now also holds secrets/.gitleaks-baseline.json,
            # so a sibling ignore file there is the plausible shape.
            for ignore_file in ".gitleaksignore" "''${submodules[@]/%//.gitleaksignore}"; do
              if [ -e "$ignore_file" ]; then
                echo "hook-gitleaks: $ignore_file suppresses findings outside the reviewed baselines and cannot be disabled; remove it and record them in .gitleaks/baseline.json or the matching <submodule>/.gitleaks-baseline.json instead" >&2
                exit 1
              fi
            done

            if [ "$changed" -eq 1 ] \
              && [ -z "''${PRE_COMMIT_REMOTE_NAME:-}" ] \
              && [ -z "''${PRE_COMMIT_FROM_REF:-}''${PRE_COMMIT_TO_REF:-}" ]; then
              snapshot=$(mktemp -d)
              trap 'rm -rf -- "$snapshot"' EXIT
              scan_changed() {
                local repo=$1 destination=$2 path mode filemode blob _rest
                local count=0
                mkdir -p "$destination"
                git_in_repo "$repo" diff --cached --name-only --diff-filter=ACMRT -z > "$snapshot/staged"
                git_in_repo "$repo" diff --name-only --diff-filter=ACMRT -z > "$snapshot/working"
                git_in_repo "$repo" ls-files --others --exclude-standard -z >> "$snapshot/working"
                while IFS= read -r -d "" path; do
                  # --literal-pathspecs prevents a leading `:` from reading as
                  # pathspec magic or glob characters from matching another
                  # index entry; cat-file blob avoids `git show ":$path"`
                  # parsing a leading `[0-3]:` as a merge stage prefix.
                  mode=$(git_in_repo "$repo" --literal-pathspecs ls-files -s -- "$path")
                  filemode=""
                  blob=""
                  if [ -n "$mode" ]; then
                    read -r filemode blob _rest <<< "$mode"
                  fi
                  case "$filemode" in
                    100644|100755)
                      mkdir -p -- "$destination/index/$(dirname -- "$path")"
                      git_in_repo "$repo" cat-file blob "$blob" > "$destination/index/$path"
                      if [ "$repo" = secrets ] && is_binary "$destination/index/$path"; then
                        rm -- "$destination/index/$path"
                        echo "hook-gitleaks: skipping binary file in $repo (index)" >&2
                      else
                        count=$((count + 1))
                      fi
                      ;;
                  esac
                done < "$snapshot/staged"
                while IFS= read -r -d "" path; do
                  if [ -f "$repo/$path" ] && [ ! -L "$repo/$path" ]; then
                    if [ "$repo" = secrets ] && is_binary "$repo/$path"; then
                      echo "hook-gitleaks: skipping binary file in $repo (worktree)" >&2
                      continue
                    fi
                    mkdir -p -- "$destination/worktree/$(dirname -- "$path")"
                    cp -- "$repo/$path" "$destination/worktree/$path"
                    count=$((count + 1))
                  fi
                done < "$snapshot/working"
                echo "hook-gitleaks: $repo: scanning $count changed file versions (index, worktree and untracked); repository history is NOT scanned" >&2
              }

              scan_changed . "$snapshot/superproject"
              gitleaks dir "''${common[@]}" --config ".gitleaks/default.toml" "$snapshot/superproject" || status=1
              for sm in "''${submodules[@]}"; do
                [ -e "$sm/.git" ] || continue
                submodule_config=".gitleaks/default.toml"
                for private_gitlink in "''${private_config_gitlinks[@]}"; do
                  if [ "$sm" = "$private_gitlink" ]; then
                    submodule_config=".gitleaks/secrets.toml"
                    break
                  fi
                done
                scan_changed "$sm" "$snapshot/submodule"
                gitleaks dir "''${common[@]}" --config "$submodule_config" "$snapshot/submodule" || status=1
                rm -rf -- "$snapshot/submodule"
              done
              exit "$status"
            fi

            # gitleaks git reads whatever the clone has, so a shallow
            # superproject scans only the fetched tip and exits 0 with "no
            # leaks found": the same vacuous green the submodule assertion
            # below guards against, on a cheaper trigger. The only thing
            # keeping the CI scan honest is fetch-depth: 0 in
            # .github/workflows/check.yml, which nothing verifies stays set,
            # and format-and-gitleaks is the only credential gate on the merge path.
            # A --depth working copy does the same to every local pre-push.
            # The commit count as well as the shallow test, matching the
            # submodule assertion below. Clear Git's redirect variables first:
            # a valid alternate repository gives a large non-zero count with
            # shallow=false, so the count alone cannot prove which history the
            # pass will scan.
            # A push publishes a range, not a history, but gitleaks with no
            # --log-opts runs `git log -p -U0 --full-history --all`, so every
            # pre-push re-read every already-published commit. On this
            # repository that is 4328 commits and 37.65 MB for 27.5s, against
            # 0.06s for the ten commits actually being sent. pre-commit's
            # hook_impl.py computes the pair from the pre-push stdin line: the
            # sha the remote holds for the ref, and the tip it is about to
            # receive.
            #
            # Absent variables mean full history, and that half is the
            # load-bearing one: check.yml's format-and-gitleaks runs
            # `nix run .#hook-gitleaks` runs the hook without --changed or a
            # range, so the merge-path sweep this hook
            # is the only credential gate for still reads everything.
            # hook_impl.py also omits both variables when the push carries a
            # root commit, which is that same full-history case, and resolves
            # them from the first pushed ref only, so the scope below reads
            # --branches --tags rather than this pair alone.
            #
            # Resolved rather than trusted: the values arrive in the
            # environment, they are interpolated into a --log-opts string
            # gitleaks splits on spaces before handing it to git log, and a
            # pair naming no commit here would leave that log command failing
            # while gitleaks still printed "no leaks found" and exited 0.
            range_from=""
            range_to=""
            if [ -n "''${PRE_COMMIT_FROM_REF:-}" ] && [ -n "''${PRE_COMMIT_TO_REF:-}" ]; then
              if resolved_from=$(git_in_repo . rev-parse --verify --quiet "''${PRE_COMMIT_FROM_REF}^{commit}") \
                && resolved_to=$(git_in_repo . rev-parse --verify --quiet "''${PRE_COMMIT_TO_REF}^{commit}"); then
                range_from="$resolved_from"
                range_to="$resolved_to"
              else
                echo "hook-gitleaks: PRE_COMMIT_FROM_REF and PRE_COMMIT_TO_REF do not both name commits in this repository; scanning the full history rather than a range that resolves to nothing" >&2
              fi
            fi

            # The push destination from pre-commit's run.py: a remote name, or
            # the URL when one is pushed to directly. Bare --remotes counts
            # every remote's tracking refs as published, so a commit only a
            # second remote holds would go unscanned. A value carrying a space
            # excludes nothing instead: gitleaks splits --log-opts on spaces,
            # and the git log failure that follows still prints "no leaks
            # found".
            remotes_arg="--remotes"
            case "''${PRE_COMMIT_REMOTE_NAME:-}" in
              "") ;;
              *[[:space:]]*) remotes_arg="" ;;
              *) remotes_arg="--remotes=''${PRE_COMMIT_REMOTE_NAME}" ;;
            esac

            # $range_from..$range_to bounds the first pushed ref only:
            # `git push origin main topic` reports main's pair, and check.yml
            # never scans a topic push. Every local branch and tag the
            # destination's tracking refs do not reach stands in for whatever
            # else the push carries; a stale tracking ref only widens the walk.
            # Walked before either pass so a walk git rejects stops the hook
            # rather than reaching gitleaks as a git log that fails green.
            push_scope=""
            range_commits=()
            if [ -n "$range_to" ]; then
              push_scope="$range_to --branches --tags --not $range_from''${remotes_arg:+ $remotes_arg}"
              range_commits_raw=$(git_in_repo . rev-list "$range_to" --branches --tags --not "$range_from" ''${remotes_arg:+"$remotes_arg"})
              if [ -n "$range_commits_raw" ]; then
                mapfile -t range_commits <<<"$range_commits_raw"
              fi
            fi

            super_commits=$(git_in_repo . rev-list --all --count)
            super_shallow=$(git_in_repo . rev-parse --is-shallow-repository)
            if [ "$super_commits" -eq 0 ] || [ "$super_shallow" != "false" ]; then
              echo "hook-gitleaks: superproject pass would read an incomplete history (commits=$super_commits, shallow=$super_shallow); refusing to report the repository clean (run 'git fetch --unshallow' locally, or set fetch-depth: 0 on the checkout step in CI)" >&2
              exit 1
            fi

            # One baseline per pass, because fingerprints carry the shas of the
            # repository they came from, so the superproject's entries can never
            # match a submodule finding. The submodule's baseline lives inside
            # the submodule rather than here: a report entry carries File,
            # Commit, Link, Author, Email, Date and the full commit Message, and
            # --redact masks only Match and Secret, so recording a secrets/
            # finding in this repository would publish that private history's
            # metadata in a public one. Inside the submodule it is also reviewed
            # in the repository whose history it describes, and only present when
            # the submodule is checked out, which is already the pass's guard.
            # Record a new entry with the same flags this hook uses:
            #   gitleaks git --no-banner --redact --ignore-gitleaks-allow \
            #     --config .gitleaks/default.toml \
            #     --report-path .gitleaks/baseline.json .
            #   gitleaks git --no-banner --redact --ignore-gitleaks-allow \
            #     --config .gitleaks/secrets.toml \
            #     --report-path secrets/.gitleaks-baseline.json ./secrets
            # Any gitlink outside private_config_gitlinks is scanned with
            # .gitleaks/default.toml, so record its baseline with that config:
            # .gitleaks/secrets.toml suppresses the KV note the default pass
            # reports, and the resulting baseline would lack that fingerprint.
            #   gitleaks git --no-banner --redact --ignore-gitleaks-allow \
            #     --config .gitleaks/default.toml \
            #     --report-path <gitlink>/.gitleaks-baseline.json ./<gitlink>
            # Matching is by fingerprint, so a raw baseline would still suppress,
            # but it commits the credential in plaintext. Dropping
            # --ignore-gitleaks-allow instead yields a baseline without the
            # fingerprint this hook reports, so the finding stays unsuppressable.
            # Announced, because a baseline is the one suppression channel this
            # hook keeps: a pass that filtered findings prints the same "no leaks
            # found" as one that filtered none, and for the submodule the list
            # doing the filtering lives in the private repository, so a reviewer
            # here cannot see what a clean result was measured against.
            # Built after the enumeration, ignore and history guards above
            # rather than before them: all three exit 1 without running this
            # pass, and announcing a filtered scan first would print that line
            # ahead of a refusal saying the pass never ran at all.
            git_args=("''${common[@]}" --config ".gitleaks/default.toml")
            if [ -n "$range_to" ]; then
              # --full-history spelled out: supplying --log-opts replaces
              # gitleaks' whole default argument list, `--full-history --all`
              # included, rather than appending to it.
              # Announced for the reason the baseline announcements below are:
              # a scoped pass prints the same "no leaks found" as one that read
              # every commit, and here that verdict covers only what this push
              # adds.
              git_args+=(--log-opts "--full-history $push_scope")
              echo "hook-gitleaks: superproject pass scoped to --full-history $push_scope, the commits this push can publish; the full history is swept by check.yml's format-and-gitleaks" >&2
            fi
            if [ -f ".gitleaks/baseline.json" ]; then
              git_args+=(--baseline-path ".gitleaks/baseline.json")
              echo "hook-gitleaks: superproject pass filtered by .gitleaks/baseline.json" >&2
            fi

            # History pass: catches a credential that was committed and later
            # removed, which a worktree scan can no longer see. Clear the same
            # six variables as the submodule pass: cd "$root" pins the tree,
            # so clearing them restores discovery from that tree, while a
            # GIT_DIR pointed at another repository would otherwise make this
            # pass scan the wrong history.
            (
              unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR \
                GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
                GIT_INDEX_FILE
              gitleaks git "''${git_args[@]}" .
            ) || status=1

            # Submodule history: the superproject pass sees only the gitlink, so
            # nothing here covered secrets/ before this. Deliberately git and not
            # a `gitleaks dir` filesystem walk: dir mode ignores .gitignore, and
            # the patterns this repo reserves for local plaintext (secrets/*.dec*
            # from a local sops -d, plus *.key, *.pem, *.agekey, .env, id_*) are
            # exactly what such a pass would uniquely add, so at pre-push it
            # would block every push during a normal decrypt. Everything being
            # pushed is committed, so the git passes already cover it. Guarded
            # because the submodule may not be checked out; .git is a file there,
            # not a directory, so -e not -d.
            for sm in "''${submodules[@]}"; do
            submodule_config=".gitleaks/default.toml"
            for private_gitlink in "''${private_config_gitlinks[@]}"; do
              if [ "$sm" = "$private_gitlink" ]; then
                submodule_config=".gitleaks/secrets.toml"
                break
              fi
            done
            sub_args=("''${common[@]}" --config "$submodule_config")

            # What a superproject push publishes for a gitlink is the history
            # its pointer newly reaches, so the range is read out of the pushed
            # trees rather than carried over from the superproject's own shas,
            # which name nothing in the submodule. An unmoved pointer
            # publishes nothing and skips the pass entirely, which is where the
            # 8.8s this repository spent re-reading secrets/ on every push goes.
            # rev-parse resolves <tree-ish>:<path> to the commit id a gitlink
            # entry records; it fails on a path the pushed tip does not carry
            # and on a nested gitlink, whose entry lives in its parent's tree
            # rather than the superproject's, and either falls back to the full
            # history rather than to a skip.
            sub_log_opts=""
            sub_range_commits=()
            sub_unmoved=""
            if [ -n "$range_to" ]; then
              if link_new=$(git_in_repo . rev-parse --verify --quiet "$range_to:$sm"); then
                link_old=$(git_in_repo . rev-parse --verify --quiet "$range_from:$sm" || true)
                # Every gitlink value a published commit records, not the two
                # endpoints: a bump reverted, rebased or merged away inside one
                # push is no ancestor of $link_new, so $link_old..$link_new
                # never walks it, and a revert to $link_old reads as unmoved.
                link_values=()
                declare -A link_seen=()
                for range_commit in "''${range_commits[@]}"; do
                  if link_at=$(git_in_repo . rev-parse --verify --quiet "$range_commit:$sm") \
                    && [ "$link_at" != "$link_old" ] \
                    && [ -z "''${link_seen[$link_at]+set}" ]; then
                    link_seen[$link_at]=1
                    link_values+=("$link_at")
                  fi
                done
                if [ "''${#link_values[@]}" -eq 0 ]; then
                  sub_unmoved=1
                elif [ -n "$link_old" ]; then
                  sub_log_opts="--full-history ''${link_values[*]} --not $link_old"
                  sub_range_commits=("$link_old" "''${link_values[@]}")
                else
                  sub_log_opts="--full-history ''${link_values[*]}"
                  sub_range_commits=("''${link_values[@]}")
                fi
              else
                echo "hook-gitleaks: $range_to records no gitlink at $sm, so this push's range for it is unknown; scanning its full history instead" >&2
              fi
            fi
            if [ -n "$sub_unmoved" ]; then
              # Said rather than skipped quietly, for the reason the absent
              # checkout below is warned about: the pass produced no verdict,
              # and the push that does move this pointer is what scans the
              # history in between. CI is no backstop here, since format-and-gitleaks
              # never checks a gitlink out.
              echo "hook-gitleaks: $sm/ keeps gitlink $link_new across this push, so this push publishes no history for it and it was NOT scanned" >&2
              continue
            fi
            if [ -e "$sm/.git" ]; then
              # git exports GIT_DIR to its hooks and gitleaks shells out to git,
              # so an inherited GIT_DIR overrides the path argument and silently
              # rescans the superproject instead. Caught by pre-push: with
              # GIT_DIR set to this linked worktree's git dir the pass reported
              # 2971 superproject commits rather than the submodule's 51. The
              # other five redirect git the same way and fail differently rather
              # than not at all: GIT_COMMON_DIR or GIT_OBJECT_DIRECTORY alone
              # yields 0 commits scanned and "no leaks found", a pass that
              # reports success without reading anything.
              (
                unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR \
                  GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
                  GIT_INDEX_FILE
                # Assert the pass reads the submodule's history rather than
                # trusting the enumeration above to be complete: any redirect it
                # misses, and an initialised-but-empty submodule, both end in
                # "0 commits scanned" and exit 0. Since format-and-gitleaks made this
                # hook the only credential gate on the merge path, that would be
                # a green check over an unscanned repository. Shallow too, and
                # not because a count of zero implies it: clone
                # --shallow-submodules, and submodule.secrets.shallow in
                # .gitmodules or local config, each leave a one-commit clone
                # that satisfies any lower bound while hiding the other fifty.
                sub_commits=$(git -C "$sm" rev-list --all --count)
                sub_shallow=$(git -C "$sm" rev-parse --is-shallow-repository)
                if [ "$sub_commits" -eq 0 ] || [ "$sub_shallow" != "false" ]; then
                  echo "hook-gitleaks: submodule pass would read an incomplete history (commits=$sub_commits, shallow=$sub_shallow); refusing to report $sm/ clean (run 'git submodule update --init $sm', and 'git -C $sm fetch --unshallow' if it was cloned shallow)" >&2
                  exit 1
                fi
                # The range's endpoints come from the superproject's trees, so
                # a clone that never fetched one of them leaves git log exiting
                # non-zero inside gitleaks, which logs the failure and still
                # prints "no leaks found" and exits 0: verified on 8.30.1
                # against an unresolvable range. Falling back to the full
                # history keeps that from becoming the pass's verdict.
                for sub_range_commit in ''${sub_range_commits[@]+"''${sub_range_commits[@]}"}; do
                  if ! git -C "$sm" rev-parse --verify --quiet "$sub_range_commit^{commit}" >/dev/null; then
                    echo "hook-gitleaks: $sm/ has no commit $sub_range_commit, which the pushed range records for it; scanning its full history instead (run 'git -C $sm fetch')" >&2
                    sub_log_opts=""
                    break
                  fi
                done
                if [ -n "$sub_log_opts" ]; then
                  snapshot=$(mktemp -d)
                  trap 'rm -rf -- "$snapshot"' EXIT
                  mkdir -p "$snapshot/files"
                  read -r -a revisions <<< "$sub_log_opts"
                  git -C "$sm" rev-list "''${revisions[@]}" > "$snapshot/commits" || exit 1
                  declare -A seen_blobs=()
                  count=0
                  while IFS= read -r commit; do
                    git -C "$sm" diff-tree --root -m --no-commit-id --raw --no-abbrev \
                      --no-textconv --no-ext-diff --no-renames -r -z "$commit" > "$snapshot/paths" || exit 1
                    while IFS= read -r -d "" entry <&3; do
                      IFS= read -r -d "" path <&3 || exit 1
                      read -r _oldmode mode _oldblob blob _change <<< "''${entry#:}"
                      case "$mode" in 100644|100755) ;; *) continue ;; esac
                      key="$blob:$path"
                      [ -z "''${seen_blobs[$key]+set}" ] || continue
                      seen_blobs[$key]=1
                      parent="''${path%/*}"
                      [ "$parent" != "$path" ] || parent=.
                      mkdir -p -- "$snapshot/files/$commit/$parent" || exit 1
                      git -C "$sm" cat-file blob "$blob" > "$snapshot/files/$commit/$path" || exit 1
                      if [ "$sm" = secrets ] && is_binary "$snapshot/files/$commit/$path"; then
                        rm -- "$snapshot/files/$commit/$path" || exit 1
                        echo "hook-gitleaks: skipping binary blob in $sm" >&2
                        continue
                      fi
                      count=$((count + 1))
                    done 3< "$snapshot/paths"
                  done < "$snapshot/commits"
                  echo "hook-gitleaks: submodule pass scoped to $sub_log_opts; scanning $count unique changed file versions in $sm without patches" >&2
                  gitleaks dir "''${sub_args[@]}" "$snapshot/files"
                  exit "$?"
                fi
                sub_args+=(--log-opts "--full-history --all --no-text --no-textconv --no-ext-diff")
                # Built after the history guard above rather than before it, for
                # the reason the superproject's announcement moved below its own
                # guards: a shallow gitlink can still carry a committed
                # .gitleaks-baseline.json, so announcing first would claim a
                # filtered scan ran ahead of a refusal saying the pass never ran
                # at all.
                if [ -f "$sm/.gitleaks-baseline.json" ]; then
                  sub_args+=(--baseline-path "$sm/.gitleaks-baseline.json")
                  echo "hook-gitleaks: submodule pass filtered by $sm/.gitleaks-baseline.json, reviewed only in that gitlink's own repository" >&2
                fi
                # ./ rather than a bare "$sm": every earlier use of $sm is
                # either git -C's argument, which binds unconditionally, or
                # string concatenation, but this is a bare positional, so a
                # gitlink named e.g. "-v" would parse as a flag, leave the
                # command with no source, and silently rescan the superproject
                # this pass already covers instead of $sm.
                gitleaks git "''${sub_args[@]}" "./$sm"
              ) || status=1
            else
              # Say so rather than let a partial run read as full coverage: the
              # index records a gitlink at secrets/, so an absent checkout means
              # its history was not scanned, not that it is clean. Warned and not
              # refused because this is the state in CI, where format-and-gitleaks
              # never checks the submodule out, and in every fresh
              # `git worktree add` tree, which this repo's workflow requires per
              # change.
              echo "hook-gitleaks: $sm/ is not checked out; its history was NOT scanned and this run covers the superproject only (run 'git submodule update --init $sm' to cover it)" >&2
            fi
            done

            exit "$status"
          '';
      };
    };
}
