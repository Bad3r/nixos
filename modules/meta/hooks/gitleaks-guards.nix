# The refusal branches in hook-gitleaks are reachable from no other check:
# pre-commit.check.enable = false keeps the hook out of `checks`, and
# check.yml's format-and-gitleaks exercises exactly one path, a full clone with
# secrets/ absent and no ignore file. Since that job made this hook the only
# credential gate on the merge path, a branch that stops refusing produces a
# green check rather than an eval error, which is the failure every guard here
# was added to prevent.
#
# Unlike gitleaks-allowlist-scope this cannot throw at eval: the branches are
# shell, so proving them needs the built hook run against real repositories.
# check-compliance forces drvPaths and never builds check outputs, so this
# derivation is built explicitly by the format-and-gitleaks job. Adding it to `checks`
# alone would assert nothing.
{ rootPath, ... }:
{
  perSystem =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      managedConfigNames = map (n: ".gitleaks/${n}") (
        lib.filter (lib.hasSuffix ".toml") (lib.attrNames (builtins.readDir (rootPath + "/.gitleaks")))
      );
    in
    {
      checks.hook-gitleaks-guards =
        pkgs.runCommandLocal "hook-gitleaks-guards"
          {
            nativeBuildInputs = [
              pkgs.git
              # Recording a baseline fixture needs gitleaks directly; the hook's
              # writeShellApplication wrapper puts it on its own PATH, not the
              # builder's.
              pkgs.gitleaks
              config.packages.hook-gitleaks
            ];
          }
          ''
            set -euo pipefail

            export HOME="$PWD/home"
            mkdir -p "$HOME"
            export GIT_CONFIG_GLOBAL="$HOME/gitconfig"
            : > "$GIT_CONFIG_GLOBAL"
            export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@invalid
            export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@invalid

            work="$PWD/work"
            mkdir -p "$work"

            rc=0
            hook_out=""
            run_hook() {
              set +e
              hook_out=$(hook-gitleaks "$@" 2>&1)
              rc=$?
              set -e
            }

            # The environment pre-commit's hook_impl.py builds for the pre-push
            # stage, with the push destination as an optional third argument.
            # Exported rather than passed as a prefix assignment so the
            # variables are gone again afterwards: every fixture above asserts
            # the full-history path, and a leaked variable would quietly move
            # them onto the range path instead.
            run_hook_range() {
              export PRE_COMMIT_FROM_REF="$1" PRE_COMMIT_TO_REF="$2"
              [ $# -lt 3 ] || export PRE_COMMIT_REMOTE_NAME="$3"
              run_hook --changed
              unset PRE_COMMIT_FROM_REF PRE_COMMIT_TO_REF PRE_COMMIT_REMOTE_NAME
            }

            fail() {
              echo "hook-gitleaks-guards: FAIL: $1" >&2
              echo "--- exit $rc, hook output ---" >&2
              printf '%s\n' "$hook_out" >&2
              exit 1
            }

            # A refusal must emit no gitleaks result line at all. "no leaks found"
            # and "leaks found: N" share that substring, so one test covers both:
            # the point of every refusal is that no verdict was reached.
            expect_refusal() {
              [ "$rc" -ne 0 ] || fail "$1: expected a nonzero exit, got $rc"
              if printf '%s' "$hook_out" | grep -q 'leaks found'; then
                fail "$1: refusal still emitted a gitleaks result line"
              fi
              printf '%s' "$hook_out" | grep -q "$2" || fail "$1: refusal did not mention '$2'"
            }

            # The submodule refusal is reached only after the superproject pass has
            # legitimately scanned and reported, so it cannot claim zero result
            # lines. Counting them is the equivalent assertion: exactly one means the
            # superproject was read and the submodule pass produced no verdict.
            expect_refusal_after_superproject() {
              [ "$rc" -eq 1 ] || fail "$1: expected exit 1, got $rc"
              lines=$(printf '%s\n' "$hook_out" | grep -c 'leaks found' || true)
              [ "$lines" -eq 1 ] || fail "$1: expected 1 result line (superproject only), got $lines"
              printf '%s' "$hook_out" | grep -q "$2" || fail "$1: refusal did not mention '$2'"
            }

            expect_clean() {
              [ "$rc" -eq 0 ] || fail "$1: expected exit 0, got $rc"
              printf '%s' "$hook_out" | grep -q 'no leaks found' || fail "$1: no clean result line"
            }

            expect_finding() {
              [ "$rc" -eq 1 ] || fail "$1: expected exit 1, got $rc"
              printf '%s' "$hook_out" | grep -q 'leaks found:' || fail "$1: credential went undetected"
            }

            # The source contract check quantifies over the configs in the
            # tree, while the hook selects configs through shell literals. Keep
            # the two directions load-bearing: a config with a contract must
            # reach a --config branch or it would read as reviewed while
            # governing no scan.
            hook_selections=$(
              grep -v '^[[:space:]]*#' ${config.packages.hook-gitleaks}/bin/hook-gitleaks \
                | grep -E -- '--config|_config=' || true
            )
            for cfg in ${lib.escapeShellArgs managedConfigNames}; do
              printf '%s\n' "$hook_selections" | grep -qF -- "$cfg" \
                || fail "managed config $cfg is in the tree but never reaches a --config branch"
            done

            # The converse direction, argument side: every --config/-c
            # argument the hook passes must be one of the two reviewed
            # tokens, rather than trying to enumerate every spelling that
            # could produce an unreviewed one. A literal not ending in
            # .toml, a variable whose name does not end in _config, a second
            # variable also named *_config, gitleaks' own -c shorthand for
            # --config, or dropping the quotes around the value all defeated
            # earlier attempts at this check that tried to extract and judge
            # the value instead of pinning the argument token itself. This
            # bounds which variable may reach --config/-c; it does not bound
            # what that variable is assigned, which the next check covers.
            # -c[ =]* alone, without also requiring the flag to start a
            # shell word, would match inside --count on the two rev-list
            # --all --count lines below (the '-c' at its second and third
            # characters), yielding a spurious "ount" token; gitleaks' own
            # -c is a pflag shorthand, which also takes an attached value
            # with no separator ("-c\".gitleaks-rogue.toml\""), so a bare
            # [ =]+ requirement would miss it the same way the unquoted case
            # was missed above.
            hook_config_args=$(
              grep -v '^[[:space:]]*#' ${config.packages.hook-gitleaks}/bin/hook-gitleaks \
                | grep -oE -- '(^|[[:space:]("])(--config[ =]+|-c[ =]*)("[^"]*"|[^[:space:];&|)]+)' \
                | sed -E 's/^[[:space:]("]*(--config|-c)[ =]*//' | sort -u || true
            )
            expected_config_args=$(printf '%s\n' '".gitleaks/default.toml"' '"$submodule_config"' | sort -u)
            [ "$hook_config_args" = "$expected_config_args" ] \
              || fail "hook passes --config/-c arguments outside the reviewed set: $hook_config_args"

            # The converse direction, value side: the argument pin above
            # proves only that $submodule_config is the reviewed variable
            # reaching --config, not that every value ever assigned to it is
            # a managed config. A third branch assigning
            # submodule_config="ci/rogue.toml" passes the pin above (the
            # token is still "$submodule_config") and the config->hook
            # loop before it (both existing managed names still reach a
            # branch), so nothing else catches it. Extraction accepts an
            # unquoted or $-valued right-hand side rather than excluding
            # them: neither can equal a literal managed name below, so the
            # membership test rejects both on its own, the same way it
            # already rejects any other unreviewed literal. Pinned by exact
            # set, like the argument check above, rather than a membership
            # loop over the extraction: every other check in this file fails
            # closed on broken extraction because it is an equality test, but
            # a membership loop over an empty result runs zero iterations and
            # reports success. Renaming submodule_config to a name not ending
            # in _config would have emptied this extraction while the
            # argument pin and the config->hook loop both stayed green,
            # since neither reads this variable's name. The unquoted `for val
            # in $hook_config_values` this replaces was also subject to glob
            # expansion against the build directory's own files.
            hook_config_values=$(
              grep -v '^[[:space:]]*#' ${config.packages.hook-gitleaks}/bin/hook-gitleaks \
                | grep -oE -- '[A-Za-z_]*_config=[^[:space:];&|)]+' \
                | sed -E 's/^[A-Za-z_]*_config=//' | tr -d '"' | sort -u || true
            )
            expected_config_values=$(printf '%s\n' ".gitleaks/default.toml" ".gitleaks/secrets.toml" | sort -u)
            [ "$hook_config_values" = "$expected_config_values" ] \
              || fail "hook assigns a *_config variable outside the reviewed set: $hook_config_values"

            # Both checks above bound --config/-c as gitleaks receives it
            # from this hook's own argv construction; they do not, and are
            # not meant to, bound every mechanism gitleaks itself accepts a
            # config through. `gitleaks git --help` documents an env var,
            # GITLEAKS_CONFIG, as a lower-precedence alternative to
            # --config/-c: an added `export GITLEAKS_CONFIG=...` or inline
            # `GITLEAKS_CONFIG=... gitleaks ...` would reach gitleaks by a
            # path neither check inspects. Closing that, or any further
            # argv-quoting spelling beyond the ones already found across
            # several review rounds, is out of scope here: every change to
            # this file already goes through the same PR review that would
            # need to introduce such a line in the first place, which is the
            # threat these two checks harden against a hand-edit slipping
            # past, not an adversary who can commit here unreviewed.


            # Which gitlinks may be scanned with the private config, not only
            # which configs exist: .gitleaks/secrets.toml carries a
            # content-triggered suppression that kvUnexpectedIn keeps out of
            # every other source, and the hook's own recipient list is
            # bounded by nothing else. Appending a name here would hand that
            # suppression to another gitlink with no fixture and no eval
            # branch noticing, since nothing else reads this array. Widening
            # it is a deliberate edit to this check.
            hook_private=$(
              grep -v '^[[:space:]]*#' ${config.packages.hook-gitleaks}/bin/hook-gitleaks \
                | grep -oE 'private_config_gitlinks[^ ]*=[^;&|]*' || true
            )
            [ "$hook_private" = "private_config_gitlinks=(secrets)" ] \
              || fail "hook grants the private config to an unreviewed gitlink set: $hook_private"
            # Bound by statement count as well, because populating a bash array
            # needs no = adjacent to the name: read -a private_config_gitlinks
            # or mapfile -t private_config_gitlinks would leave the equality
            # above true while holding an entry nothing reviewed. The reviewed
            # script names the array on exactly three lines: the assignment
            # and the changed-file and history loops that read it.
            hook_private_mentions=$(
              grep -v '^[[:space:]]*#' ${config.packages.hook-gitleaks}/bin/hook-gitleaks \
                | grep -c 'private_config_gitlinks' || true
            )
            [ "$hook_private_mentions" -eq 3 ] \
              || fail "hook names private_config_gitlinks on $hook_private_mentions lines; only the reviewed assignment and its two reads are permitted"

            # The configs that actually ship, not a stand-in. gitleaks-allowlist-scope
            # can only pin the config text, and states so: the KV entry's
            # targetRules exists against a vector triggered by file content,
            # which no static check can reach. This suite runs real gitleaks
            # over real repositories, so it is the only place that behaviour is
            # reachable at all, and a stand-in config left it asserted by
            # nothing.
            write_config() {
              mkdir -p "$1/.gitleaks"
              ${lib.concatMapStringsSep "\n              " (
                n: "printf '%s' ${lib.escapeShellArg (builtins.readFile (rootPath + "/${n}"))} > \"$1/${n}\""
              ) managedConfigNames}
            }

            # A repository the hook reports clean: config committed, one ordinary
            # file, nothing else.
            new_repo() {
              git init -q --initial-branch=main "$1"
              write_config "$1"
              echo ordinary > "$1/file.txt"
              git -C "$1" add -A
              git -C "$1" commit -qm "base"
            }

            echo "hook-gitleaks-guards: 1/39 missing .gitleaks/default.toml"
            new_repo "$work/no-config"
            git -C "$work/no-config" rm -q --cached .gitleaks/default.toml
            rm "$work/no-config/.gitleaks/default.toml"
            git -C "$work/no-config" commit -qm "drop config"
            cd "$work/no-config" && run_hook
            expect_refusal "missing .gitleaks/default.toml" 'gitleaks/default.toml is missing'

            # The second iteration of the same loop, which fixture 1 never
            # reaches because it refuses on .gitleaks/default.toml first. Not covered by
            # gitleaks erroring on a missing --config either: in the state CI
            # runs in, secrets/ is absent and the submodule pass never executes,
            # so the job stays green while the config governing the private
            # submodule's scan is gone from the tree.
            echo "hook-gitleaks-guards: 2/39 missing .gitleaks/secrets.toml"
            new_repo "$work/no-sub-config"
            git -C "$work/no-sub-config" rm -q --cached .gitleaks/secrets.toml
            rm "$work/no-sub-config/.gitleaks/secrets.toml"
            git -C "$work/no-sub-config" commit -qm "drop submodule config"
            cd "$work/no-sub-config" && run_hook
            expect_refusal "missing .gitleaks/secrets.toml" 'gitleaks/secrets.toml is missing'

            echo "hook-gitleaks-guards: 3/39 .gitleaksignore at the repository root"
            new_repo "$work/ignore-root"
            touch "$work/ignore-root/.gitleaksignore"
            cd "$work/ignore-root" && run_hook
            expect_refusal "root .gitleaksignore" '\.gitleaksignore suppresses findings'

            # Discovery is source-relative, so this file would filter the
            # submodule pass while a root-only guard saw nothing. The guarded
            # roots come from the index now, so the fixture records a gitlink:
            # a .gitleaksignore beside a plain directory is read by no pass and
            # guarding it would be guarding nothing. No checkout is needed, since
            # the branch tests the path rather than the clone.
            echo "hook-gitleaks-guards: 4/39 .gitleaksignore inside a submodule root"
            new_repo "$work/ignore-sub"
            git -C "$work/ignore-sub" update-index --add \
              --cacheinfo 160000,0000000000000000000000000000000000000001,secrets
            git -C "$work/ignore-sub" commit -qm "record a gitlink"
            mkdir -p "$work/ignore-sub/secrets"
            touch "$work/ignore-sub/secrets/.gitleaksignore"
            cd "$work/ignore-sub" && run_hook
            expect_refusal "secrets/.gitleaksignore" 'secrets/\.gitleaksignore suppresses findings'

            echo "hook-gitleaks-guards: 5/39 shallow superproject"
            new_repo "$work/deep"
            echo second > "$work/deep/second.txt"
            git -C "$work/deep" add -A
            git -C "$work/deep" commit -qm second
            git clone -q --depth 1 "file://$work/deep" "$work/shallow"
            cd "$work/shallow" && run_hook
            expect_refusal "shallow superproject" \
              'incomplete history (commits=1, shallow=true)'

            # rev-list --all --count returns 1 here, so a lower bound of one commit
            # passes while the history stays hidden.
            echo "hook-gitleaks-guards: 6/39 shallow submodule at secrets/"
            # A second, credential-free upstream for fixtures that need a clean
            # first submodule; subup gains a credential in fixture 10.
            git init -q --initial-branch=main "$work/subup-clean"
            echo clean > "$work/subup-clean/ok.txt"
            git -C "$work/subup-clean" add -A
            git -C "$work/subup-clean" commit -qm clean
            git init -q --initial-branch=main "$work/subup"
            for n in 1 2 3; do
              echo "s$n" > "$work/subup/s$n.txt"
              git -C "$work/subup" add -A
              git -C "$work/subup" commit -qm "s$n"
            done
            new_repo "$work/shallow-sub"
            git -C "$work/shallow-sub" -c protocol.file.allow=always \
              submodule add -q --depth 1 "file://$work/subup" secrets
            git -C "$work/shallow-sub" commit -qm "add shallow submodule"
            cd "$work/shallow-sub" && run_hook
            expect_refusal_after_superproject "shallow submodule" \
              'incomplete history (commits=1, shallow=true)'

            # The hook must still detect, not merely refuse: every branch above
            # would pass on a hook that reported nothing. Assembled at build time so
            # the pattern never appears whole in this file, where the repository's
            # own scan would report it.
            # The trailing gitleaks:allow directive makes --ignore-gitleaks-allow
            # load-bearing: without that flag this line is suppressed with no config
            # edit, no fingerprint and no review. The flag is unconditional, so the
            # credential must still be reported.
            echo "hook-gitleaks-guards: 7/39 committed credential is still reported"
            new_repo "$work/leak"
            pat_prefix=ghp
            pat_body=A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8
            printf '%s_%s # gitleaks:allow\n' "$pat_prefix" "$pat_body" > "$work/leak/token.txt"
            git -C "$work/leak" add -A
            git -C "$work/leak" commit -qm "commit a credential"
            cd "$work/leak" && run_hook
            expect_finding "committed credential"
            # format-and-gitleaks prints this output into a public job log, so no
            # secret may reach it. Measured on 8.30.1: the console carries
            # Finding and Secret only under -v, which this hook does not pass,
            # so dropping --redact alone changes nothing today and this asserts
            # the pair rather than the flag. It fires the moment -v is added
            # without --redact, which is the combination that would publish the
            # credential the scan just found.
            if printf '%s' "$hook_out" | grep -q "''${pat_prefix}_''${pat_body}"; then
              fail "committed credential: the secret reached the output, so --redact is not in effect"
            fi

            echo "hook-gitleaks-guards: 8/39 clean full clone"
            new_repo "$work/clean"
            cd "$work/clean" && run_hook
            expect_clean "clean repository"

            # Warned, not refused: CI never checks secrets/ out, so refusing would
            # fail format-and-gitleaks on every run. The warning is the only thing keeping
            # a partial run from reading as full coverage.
            echo "hook-gitleaks-guards: 9/39 absent submodule warns and still scans"
            new_repo "$work/absent"
            git -C "$work/absent" update-index --add \
              --cacheinfo 160000,0000000000000000000000000000000000000001,secrets
            git -C "$work/absent" commit -qm "record a gitlink"
            cd "$work/absent" && run_hook
            expect_clean "absent submodule"
            printf '%s' "$hook_out" | grep -q 'secrets/ is not checked out' \
              || fail "absent submodule: skipped silently"

            # The submodule pass itself, which nothing above reaches: fixtures 4
            # and 6 refuse before `gitleaks git secrets` runs, fixture 9 takes the
            # else arm, and the rest carry no gitlink. secrets/ is absent in
            # format-and-gitleaks too, so this is the only place the sub_args wiring, the
            # six unsets and the scan itself are exercised.
            echo "hook-gitleaks-guards: 10/39 credential inside a full-depth submodule"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/subup/token.txt"
            git -C "$work/subup" add -A
            git -C "$work/subup" commit -qm "commit a credential in the submodule"
            new_repo "$work/sub-leak"
            git -C "$work/sub-leak" -c protocol.file.allow=always \
              submodule add -q "file://$work/subup" secrets
            git -C "$work/sub-leak" commit -qm "add submodule"
            cd "$work/sub-leak"
            # All six, because only the ones actually present in the environment
            # are asserted: with GIT_DIR alone, deleting the other three from the
            # unset list leaves the suite green. GIT_COMMON_DIR is the one the
            # commit-count assertion cannot substitute for, since that assertion
            # runs inside the same subshell and inherits the same redirect, so
            # rev-list reads the superproject's refs, returns a large non-zero
            # count with shallow=false, and passes while the scan reads nothing.
            # Exported rather than synthesised another way because git hands
            # GIT_DIR to its hooks, which is the environment pre-push runs in.
            export GIT_DIR="$work/sub-leak/.git" GIT_WORK_TREE="$work/sub-leak" \
              GIT_COMMON_DIR="$work/sub-leak/.git" \
              GIT_OBJECT_DIRECTORY="$work/sub-leak/.git/objects" \
              GIT_ALTERNATE_OBJECT_DIRECTORIES="$work/sub-leak/.git/objects" \
              GIT_INDEX_FILE="$work/sub-leak/.git/index"
            run_hook
            unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR \
              GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
              GIT_INDEX_FILE
            # The superproject pass sees only the gitlink, so a "leaks found:" line
            # can only have come from the submodule pass.
            expect_finding "submodule credential"

            # Both passes report in one run, which is the only thing that
            # exercises the `|| status=1` collection. writeShellApplication
            # prepends set -e, so without it the superproject finding aborts the
            # script and secrets/ is never scanned. Every other fixture carries a
            # finding in at most one pass, so that regression still exits 1 and
            # leaves them all green while the run covers one repository and
            # reports half the problem.
            echo "hook-gitleaks-guards: 11/39 both passes report in one run"
            new_repo "$work/both-leak"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/both-leak/token.txt"
            git -C "$work/both-leak" add -A
            git -C "$work/both-leak" commit -qm "commit a credential"
            git -C "$work/both-leak" -c protocol.file.allow=always \
              submodule add -q "file://$work/subup" secrets
            git -C "$work/both-leak" commit -qm "add submodule"
            cd "$work/both-leak" && run_hook
            expect_finding "both passes"
            lines=$(printf '%s\n' "$hook_out" | grep -c 'leaks found:' || true)
            [ "$lines" -eq 2 ] || fail "both passes: expected 2 result lines, got $lines"

            # Fixture 1 covers the config file being absent; nothing covered the
            # --config flag being absent. write_config emits only
            # `[extend] useDefault = true`, which behaves exactly like the
            # built-in defaults, so dropping the flag leaves every fixture above
            # green while both passes scan unreviewed.
            #
            # Without --config gitleaks reads only <source>/.gitleaks.toml, which
            # neither the repository root nor secrets/ holds, so either pass
            # falls back to the built-in defaults: the submodule pass then
            # reports the credential .gitleaks/secrets.toml allowlists, and the
            # superproject pass the literal both configs carry. A clean result
            # therefore proves each config reached its pass.
            echo "hook-gitleaks-guards: 12/39 the repository config reaches both passes"
            new_repo "$work/configured"
            # Both configs: .gitleaks/secrets.toml is what must reach the
            # submodule pass, and it is also an ordinary committed file that the
            # superproject pass scans, so without the same entry in
            # .gitleaks/default.toml the literal written here is itself reported.
            for cfg in .gitleaks/default.toml .gitleaks/secrets.toml; do
              printf '[[allowlists]]\ndescription = "fixture"\nregexes = ["%s_%s"]\n' \
                "$pat_prefix" "$pat_body" >> "$work/configured/$cfg"
            done
            git -C "$work/configured" add -A
            git -C "$work/configured" commit -qm "allowlist the submodule credential"
            git -C "$work/configured" -c protocol.file.allow=always \
              submodule add -q "file://$work/subup" secrets
            git -C "$work/configured" commit -qm "add submodule carrying the credential"
            cd "$work/configured" && run_hook
            expect_clean "config in effect"

            # The sub_args baseline branch, which fixture 10 does not reach: it
            # carries no secrets/.gitleaks-baseline.json, and format-and-gitleaks never
            # checks secrets/ out, so this suite is that branch's only reachable
            # caller. The announcement is asserted alongside it, because a pass
            # that filtered findings otherwise prints the same "no leaks found"
            # as one that filtered none, and for this pass the filtering list is
            # reviewed only in the private repository.
            echo "hook-gitleaks-guards: 13/39 submodule baseline filters and says so"
            new_repo "$work/sub-baselined"
            git -C "$work/sub-baselined" -c protocol.file.allow=always \
              submodule add -q "file://$work/subup" secrets
            git -C "$work/sub-baselined" commit -qm "add submodule carrying the credential"
            gitleaks git --no-banner --redact --ignore-gitleaks-allow \
              --config "$work/sub-baselined/.gitleaks/secrets.toml" \
              --report-path "$work/sub-baselined/secrets/.gitleaks-baseline.json" \
              "$work/sub-baselined/secrets" || true
            cd "$work/sub-baselined" && run_hook
            expect_clean "submodule baseline"
            printf '%s' "$hook_out" | grep -q 'submodule pass filtered by' \
              || fail "submodule baseline: filtering was not announced"

            # The baseline flag and its announcement are both load-bearing here.
            # Without the flag the planted credential remains, while without the
            # announcement a filtered result is indistinguishable from a clean
            # scan in the hook output.
            echo "hook-gitleaks-guards: 14/39 superproject baseline filters and says so"
            new_repo "$work/baselined"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/baselined/token.txt"
            git -C "$work/baselined" add -A
            git -C "$work/baselined" commit -qm "commit a credential"
            gitleaks git --no-banner --redact --ignore-gitleaks-allow \
              --config "$work/baselined/.gitleaks/default.toml" \
              --report-path "$work/baselined/.gitleaks/baseline.json" \
              "$work/baselined" || true
            cd "$work/baselined" && run_hook
            expect_clean "superproject baseline"
            printf '%s' "$hook_out" | grep -q 'superproject pass filtered by' \
              || fail "superproject baseline: filtering was not announced"

            # The other half of the superproject assertion. is-shallow-repository
            # reports false on a repository with no reachable commits, so the
            # count is what separates "read the history" from "read nothing":
            # GIT_COMMON_DIR or GIT_OBJECT_DIRECTORY pointed away from the
            # repository produces the same 0 commits, and this pass runs in the
            # ambient environment where those live.
            echo "hook-gitleaks-guards: 15/39 superproject with no commits"
            git init -q --initial-branch=main "$work/no-commits"
            write_config "$work/no-commits"
            cd "$work/no-commits" && run_hook
            expect_refusal "empty superproject" 'incomplete history (commits=0, shallow=false)'

            # The KV allowlist's targetRules, which gitleaks-allowlist-scope
            # pins in config text and explicitly cannot verify: the vector is
            # triggered by file content, so only a real scan reaches it. The
            # note belongs in the private submodule, which is the only pass
            # governed by .gitleaks/secrets.toml. Two lines, one carrying the KV
            # note alone and one carrying a Stripe live key followed by the same
            # note. The first must be suppressed, which is what the entry exists
            # for; the second must still be reported, which is what targetRules =
            # ["generic-api-key"] buys. Without it the line-target match drops
            # every rule's finding on that line and the Stripe key disappears.
            echo "hook-gitleaks-guards: 16/39 the KV allowlist suppresses only its own rule"
            new_repo "$work/kv-scope"
            git init -q --initial-branch=main "$work/kv-sub"
            kv_note='# production'
            kv_note+=" keys"
            kv_value_start=0123456789abcdef
            kv_value_end=0123456789abcdef
            kv_note+=" KV: $kv_value_start$kv_value_end"
            stripe_prefix=sk_live
            stripe_body=4eC39HqLyjWDarjtT1zdp7dc
            printf '%s\n' "$kv_note" > "$work/kv-sub/notes.md"
            printf '%s_%s %s\n' "$stripe_prefix" "$stripe_body" "$kv_note" \
              >> "$work/kv-sub/notes.md"
            git -C "$work/kv-sub" add -A
            git -C "$work/kv-sub" commit -qm "kv note, and a live key sharing a line with one"
            git -C "$work/kv-scope" -c protocol.file.allow=always \
              submodule add -q "file://$work/kv-sub" secrets
            git -C "$work/kv-scope" commit -qm "add private operational note"
            cd "$work/kv-scope" && run_hook
            expect_finding "kv target scope"
            printf '%s' "$hook_out" | grep -q 'leaks found: 1' \
              || fail "kv target scope: expected exactly one finding, the Stripe key"

            # Additional gitlinks, which is the whole point of deriving the list:
            # with secrets/ hardcoded these repositories were scanned by neither
            # pass and the run still printed "no leaks found" and exited 0. Both
            # the non-ASCII and the space-containing path carry a credential, and
            # the non-ASCII repository carries a nested gitlink too. The count is
            # asserted rather than the presence of one: with a single planted
            # credential a parser that mangles another path drops it into the
            # not-checked-out warning and the run still exits 1 on the remaining
            # finding, leaving the regression invisible.
            echo "hook-gitleaks-guards: 17/39 every gitlink is scanned, not just the first"
            git init -q --initial-branch=main "$work/second-up"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/second-up/tok.txt"
            other_kv_note='# production'
            other_kv_note+=" keys"
            other_kv_value_start=0123456789abcdef
            other_kv_value_end=0123456789abcdef
            other_kv_note+=" KV: $other_kv_value_start$other_kv_value_end"
            printf '%s\n' "$other_kv_note" > "$work/second-up/kv.txt"
            git init -q --initial-branch=main "$work/nested-up"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/nested-up/nested-tok.txt"
            git -C "$work/nested-up" add -A
            git -C "$work/nested-up" commit -qm "credential in the nested gitlink"
            git -C "$work/second-up" -c protocol.file.allow=always \
              submodule add -q "file://$work/nested-up" "nested with space"
            git -C "$work/second-up" add -A
            git -C "$work/second-up" commit -qm "credential in the nested gitlink parent"
            git init -q --initial-branch=main "$work/space-up"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/space-up/tok.txt"
            printf '%s\n' "$other_kv_note" > "$work/space-up/kv.txt"
            git -C "$work/space-up" add -A
            git -C "$work/space-up" commit -qm "credential in the space-containing submodule"
            new_repo "$work/two-subs"
            unicode_path=$(printf 'vendeur-\303\251')
            git -C "$work/two-subs" -c protocol.file.allow=always \
              submodule add -q "file://$work/subup-clean" secrets
            git -C "$work/two-subs" -c protocol.file.allow=always \
              submodule add -q "file://$work/second-up" "$unicode_path"
            git -C "$work/two-subs" -c protocol.file.allow=always \
              submodule update -q --init --recursive -- "$unicode_path"
            git -C "$work/two-subs" -c protocol.file.allow=always \
              submodule add -q "file://$work/space-up" "vendor with space"
            git -C "$work/two-subs" commit -qm "two submodules"
            cd "$work/two-subs" && run_hook
            expect_finding "second submodule"
            lines=$(printf '%s\n' "$hook_out" | grep -c 'leaks found:' || true)
            [ "$lines" -eq 3 ] || fail "second submodule: expected 3 result lines, got $lines"
            printf '%s' "$hook_out" | grep -q 'leaks found: 1' \
              || fail "nested gitlink: expected a separate finding result"
            printf '%s' "$hook_out" | grep -q 'leaks found: 2' \
              || fail "default config on other gitlinks: the second submodule KV note was suppressed"

            echo "hook-gitleaks-guards: 18/39 readable wrong index is ignored"
            new_repo "$work/wrong-index"
            git -C "$work/wrong-index" -c protocol.file.allow=always \
              submodule add -q "file://$work/subup" secrets
            git -C "$work/wrong-index" commit -qm "add credential submodule"
            new_repo "$work/decoy-index"
            export GIT_INDEX_FILE="$work/decoy-index/.git/index"
            cd "$work/wrong-index" && run_hook
            unset GIT_INDEX_FILE
            expect_finding "readable wrong index"

            echo "hook-gitleaks-guards: 19/39 unreadable index refuses before enumeration"
            new_repo "$work/broken-index"
            mv "$work/broken-index/.git/index" "$work/broken-index/.git/index.saved"
            mkdir "$work/broken-index/.git/index"
            cd "$work/broken-index" && run_hook
            expect_refusal "unreadable index" 'cannot read the index'

            echo "hook-gitleaks-guards: 20/39 valid alternate GIT_DIR is ignored"
            new_repo "$work/ambient-git-dir"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/ambient-git-dir/token.txt"
            git -C "$work/ambient-git-dir" add -A
            git -C "$work/ambient-git-dir" commit -qm "commit a credential"
            new_repo "$work/decoy-git-dir"
            export GIT_DIR="$work/decoy-git-dir/.git" \
              GIT_WORK_TREE="$work/decoy-git-dir"
            cd "$work/ambient-git-dir" && run_hook
            unset GIT_DIR GIT_WORK_TREE
            expect_finding "valid alternate GIT_DIR"

            # The superproject's baseline announcement is now built after the
            # enumeration, ignore and history guards rather than before them,
            # so a refusal from any of the three cannot be preceded by a claim
            # that a scan ran and was filtered. Shallow after a committed
            # baseline is the reachable shape: this repository carries
            # .gitleaks/baseline.json today, so any shallow checkout hits
            # exactly this combination.
            echo "hook-gitleaks-guards: 21/39 baseline announcement does not precede a refusal"
            new_repo "$work/baseline-then-shallow"
            echo second > "$work/baseline-then-shallow/second.txt"
            git -C "$work/baseline-then-shallow" add -A
            git -C "$work/baseline-then-shallow" commit -qm second
            printf '[]' > "$work/baseline-then-shallow/.gitleaks/baseline.json"
            git -C "$work/baseline-then-shallow" add -A
            git -C "$work/baseline-then-shallow" commit -qm "record an empty baseline"
            git clone -q --depth 1 "file://$work/baseline-then-shallow" "$work/baseline-then-shallow-clone"
            cd "$work/baseline-then-shallow-clone" && run_hook
            expect_refusal "baseline announcement ordering" 'incomplete history (commits=1, shallow=true)'
            if printf '%s' "$hook_out" | grep -q 'filtered by .gitleaks/baseline.json'; then
              fail "baseline announcement ordering: announced a filtered scan before refusing to run one at all"
            fi

            # The gitlink half of the same fix. A dedicated upstream rather than
            # $work/subup, which fixtures 10 through 13 also submodule-add: a
            # baseline file committed into it here would reach their clones too
            # and change what those fixtures are testing.
            echo "hook-gitleaks-guards: 22/39 gitlink baseline announcement does not precede a refusal"
            git init -q --initial-branch=main "$work/gitlink-baseline-up"
            echo one > "$work/gitlink-baseline-up/one.txt"
            git -C "$work/gitlink-baseline-up" add -A
            git -C "$work/gitlink-baseline-up" commit -qm one
            echo two > "$work/gitlink-baseline-up/two.txt"
            git -C "$work/gitlink-baseline-up" add -A
            git -C "$work/gitlink-baseline-up" commit -qm two
            printf '[]' > "$work/gitlink-baseline-up/.gitleaks-baseline.json"
            git -C "$work/gitlink-baseline-up" add -A
            git -C "$work/gitlink-baseline-up" commit -qm "record an empty baseline"
            new_repo "$work/gitlink-baseline-shallow"
            git -C "$work/gitlink-baseline-shallow" -c protocol.file.allow=always \
              submodule add -q --depth 1 "file://$work/gitlink-baseline-up" secrets
            git -C "$work/gitlink-baseline-shallow" commit -qm "add shallow submodule with a baseline"
            cd "$work/gitlink-baseline-shallow" && run_hook
            expect_refusal_after_superproject "gitlink baseline announcement ordering" \
              'incomplete history (commits=1, shallow=true)'
            if printf '%s' "$hook_out" | grep -q 'submodule pass filtered by'; then
              fail "gitlink baseline announcement ordering: announced a filtered scan before refusing to run one at all"
            fi

            # A gitlink path is a bare positional argument to the scan itself,
            # unlike every other use of $sm, which either binds to a flag
            # (git -C, [ -e ) or is pure string concatenation. update-index
            # rather than submodule add: git's own submodule subcommands warn
            # or refuse on a path that looks like an option, which is the
            # wrong layer to prove this at. Cloning straight into that path
            # reproduces the index state a genuine gitlink named this way
            # would have.
            echo "hook-gitleaks-guards: 23/39 gitlink named with a leading dash is still scanned"
            git init -q --initial-branch=main "$work/dash-up"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/dash-up/token.txt"
            git -C "$work/dash-up" add -A
            git -C "$work/dash-up" commit -qm "commit a credential"
            dash_sha=$(git -C "$work/dash-up" rev-parse HEAD)
            new_repo "$work/dash-gitlink"
            git -C "$work/dash-gitlink" update-index --add --cacheinfo "160000,$dash_sha,-v"
            git -C "$work/dash-gitlink" commit -qm "record a gitlink named -v"
            git -c protocol.file.allow=always clone -q "file://$work/dash-up" "$work/dash-gitlink/-v"
            cd "$work/dash-gitlink" && run_hook
            expect_finding "dash-prefixed gitlink"

            # Neither managed-config contract, nor the --config argument pin
            # above, constrains which reviewed config reaches which pass:
            # both would stay green if git_args pointed the superproject at
            # .gitleaks/secrets.toml instead of .gitleaks/default.toml, since that is
            # still a judged, reachable config, just wired to the wrong scan.
            # That swap would give the public superproject the Cloudflare KV
            # content suppression kvUnexpectedIn keeps out of .gitleaks/default.toml,
            # a vector triggered by file content that no eval-time check can
            # see. Reusing kv_note from fixture 16: committed directly in a
            # superproject file rather than through a private submodule, it
            # is reported only while that pass runs under .gitleaks/default.toml.
            echo "hook-gitleaks-guards: 24/39 the superproject pass carries no KV suppression"
            new_repo "$work/kv-public"
            printf '%s\n' "$kv_note" > "$work/kv-public/notes.md"
            git -C "$work/kv-public" add -A
            git -C "$work/kv-public" commit -qm "kv note in a public superproject file"
            cd "$work/kv-public" && run_hook
            expect_finding "public kv note"

            # git ls-files -s lists a conflicted gitlink once per merge
            # stage (1, 2 and 3), all with mode 160000, and git push is not
            # blocked by an unresolved index, so pre-push would otherwise
            # scan and announce the same repository three times in one run.
            # update-index --index-info constructs the conflict directly
            # rather than through a real merge: two divergent branches in a
            # second upstream, merged to produce an actual CONFLICT
            # (submodule), confirmed the shape this reproduces byte for
            # byte before this fixture was written.
            echo "hook-gitleaks-guards: 25/39 a conflicted gitlink is scanned once, not three times"
            git init -q --initial-branch=main "$work/conflict-up"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/conflict-up/token.txt"
            git -C "$work/conflict-up" add -A
            git -C "$work/conflict-up" commit -qm "commit a credential"
            conflict_sha=$(git -C "$work/conflict-up" rev-parse HEAD)
            new_repo "$work/conflict-gitlink"
            git -c protocol.file.allow=always clone -q "file://$work/conflict-up" "$work/conflict-gitlink/secrets"
            printf '160000 %s 1\tsecrets\n160000 %s 2\tsecrets\n160000 %s 3\tsecrets\n' \
              "$conflict_sha" "$conflict_sha" "$conflict_sha" \
              | git -C "$work/conflict-gitlink" update-index --index-info
            cd "$work/conflict-gitlink" && run_hook
            expect_finding "conflicted gitlink"
            lines=$(printf '%s\n' "$hook_out" | grep -c 'leaks found:' || true)
            [ "$lines" -eq 1 ] || fail "conflicted gitlink: expected exactly 1 result line (scanned once), got $lines"

            # A newline is as legal in a git path as the non-ASCII,
            # space-containing and dash-prefixed names fixtures 17 and 23
            # already cover.
            # git ls-files -s -z preserves it raw inside one NUL-delimited
            # record; the dedup fixture 25 needed round-tripped that
            # through newline-delimited text instead and split one gitlink
            # into two names that exist on neither disk nor index, scanning
            # neither and exiting 0. -z output quotes special bytes unless
            # asked not to, so --cacheinfo (an argument, not --index-info's
            # line-based stdin) is what can register the raw byte here.
            echo "hook-gitleaks-guards: 26/39 a gitlink path containing a newline is still scanned once"
            git init -q --initial-branch=main "$work/newline-up"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/newline-up/token.txt"
            git -C "$work/newline-up" add -A
            git -C "$work/newline-up" commit -qm "commit a credential"
            newline_sha=$(git -C "$work/newline-up" rev-parse HEAD)
            newline_path=$'weird\nname'
            new_repo "$work/newline-gitlink"
            mkdir -p "$work/newline-gitlink/$newline_path"
            git -c protocol.file.allow=always clone -q "file://$work/newline-up" "$work/newline-gitlink/$newline_path"
            git -C "$work/newline-gitlink" update-index --add --cacheinfo "160000,$newline_sha,$newline_path"
            cd "$work/newline-gitlink" && run_hook
            expect_finding "newline-containing gitlink"
            lines=$(printf '%s\n' "$hook_out" | grep -c 'leaks found:' || true)
            [ "$lines" -eq 1 ] || fail "newline-containing gitlink: expected exactly 1 result line, got $lines"
            if printf '%s' "$hook_out" | grep -q 'is not checked out'; then
              fail "newline-containing gitlink: the path was split and neither half was recognized as checked out"
            fi

            # Fixtures 1 to 26 all run with no PRE_COMMIT_FROM_REF or
            # PRE_COMMIT_TO_REF in the environment, so they pin the
            # full-history path that check.yml's format-and-gitleaks and the manual
            # stage take. Nothing above reaches the range path a real pre-push
            # takes, which is every push a person makes.
            echo "hook-gitleaks-guards: 27/39 a credential inside the pushed range is reported"
            new_repo "$work/range"
            range_base=$(git -C "$work/range" rev-parse HEAD)
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/range/token.txt"
            git -C "$work/range" add -A
            git -C "$work/range" commit -qm "commit a credential"
            range_leak=$(git -C "$work/range" rev-parse HEAD)
            echo later > "$work/range/later.txt"
            git -C "$work/range" add -A
            git -C "$work/range" commit -qm later
            range_tip=$(git -C "$work/range" rev-parse HEAD)
            cd "$work/range" && run_hook_range "$range_base" "$range_leak"
            expect_finding "credential inside the pushed range"

            # The deliberate coverage change rather than the speedup: a commit
            # the remote already holds is not read again, so token.txt still
            # sits in the tree at $range_tip and this run does not report it.
            # The announcement is the only thing separating that from a
            # full-history clean, which is why it is asserted here.
            echo "hook-gitleaks-guards: 28/39 a credential before the pushed range is not rescanned"
            cd "$work/range" && run_hook_range "$range_leak" "$range_tip"
            expect_clean "credential before the pushed range"
            printf '%s' "$hook_out" | grep -q "superproject pass scoped to --full-history $range_tip --branches --tags --not $range_leak --remotes," \
              || fail "credential before the pushed range: the scoped pass was not announced"

            # gitleaks logs an unresolvable --log-opts range and still prints
            # "no leaks found" and exits 0, measured on 8.30.1, so a pair
            # naming no commit here would turn every push into a vacuous green
            # rather than an error. The values arrive in the environment, which
            # is why they are resolved rather than interpolated as given.
            echo "hook-gitleaks-guards: 29/39 an unresolvable range falls back to the full history"
            cd "$work/range" \
              && run_hook_range 0000000000000000000000000000000000000001 "$range_tip"
            expect_finding "unresolvable range"
            printf '%s' "$hook_out" | grep -q 'do not both name commits' \
              || fail "unresolvable range: the fallback to the full history was not announced"

            # What a superproject push publishes for a gitlink is the history
            # its pointer newly reaches, so an unmoved pointer publishes
            # nothing and skips the pass. subup carries a credential from
            # fixture 10, so a skip that stopped skipping reports it and fails
            # here rather than passing silently.
            echo "hook-gitleaks-guards: 30/39 an unmoved gitlink is skipped and says so"
            new_repo "$work/link-unmoved"
            link_base=$(git -C "$work/link-unmoved" rev-parse HEAD)
            git -C "$work/link-unmoved" -c protocol.file.allow=always \
              submodule add -q "file://$work/subup" secrets
            git -C "$work/link-unmoved" commit -qm "add submodule carrying a credential"
            link_added=$(git -C "$work/link-unmoved" rev-parse HEAD)
            echo after > "$work/link-unmoved/after.txt"
            git -C "$work/link-unmoved" add -A
            git -C "$work/link-unmoved" commit -qm after
            link_after=$(git -C "$work/link-unmoved" rev-parse HEAD)
            cd "$work/link-unmoved" && run_hook_range "$link_added" "$link_after"
            expect_clean "unmoved gitlink"
            printf '%s' "$hook_out" | grep -q 'publishes no history for it and it was NOT scanned' \
              || fail "unmoved gitlink: the skipped pass was not announced"

            # The other side of the same read: a range that introduces the
            # gitlink has no earlier entry to bound it, so everything the new
            # pointer reaches is published and must be scanned. Distinct from
            # fixture 10, which reaches this repository through the
            # full-history path.
            echo "hook-gitleaks-guards: 31/39 a gitlink introduced in the range is scanned"
            cd "$work/link-unmoved" && run_hook_range "$link_base" "$link_added"
            expect_finding "gitlink introduced in the range"

            # The gitlink shas are read out of the superproject's trees, so a
            # clone that never fetched one leaves git log failing inside
            # gitleaks while it reports the submodule clean. update-index
            # rather than a real bump, because the point is a recorded pointer
            # the checked-out clone cannot resolve; the fallback then scans
            # that clone in full and reports subup's credential.
            echo "hook-gitleaks-guards: 32/39 a gitlink sha the clone lacks falls back to the full history"
            new_repo "$work/link-unfetched"
            git -C "$work/link-unfetched" -c protocol.file.allow=always \
              submodule add -q "file://$work/subup" secrets
            git -C "$work/link-unfetched" commit -qm "add submodule carrying a credential"
            link_unfetched_base=$(git -C "$work/link-unfetched" rev-parse HEAD)
            git -C "$work/link-unfetched" update-index \
              --cacheinfo 160000,0000000000000000000000000000000000000001,secrets
            git -C "$work/link-unfetched" commit -qm "point the gitlink at an unfetched commit"
            link_unfetched_tip=$(git -C "$work/link-unfetched" rev-parse HEAD)
            cd "$work/link-unfetched" \
              && run_hook_range "$link_unfetched_base" "$link_unfetched_tip"
            expect_finding "unfetched gitlink sha"
            printf '%s' "$hook_out" \
              | grep -q 'has no commit 0000000000000000000000000000000000000001' \
              || fail "unfetched gitlink sha: the fallback to the full history was not announced"

            # The shape a real push takes: the pointer moves, so --log-opts
            # reaches a submodule pass that reads. Fixtures 30 to 32 skip the
            # pass, take the empty link_old arm, or fall back before it.
            echo "hook-gitleaks-guards: 33/39 a bumped gitlink is scoped to the newly reached commit"
            git init -q --initial-branch=main "$work/bump-up"
            echo clean > "$work/bump-up/clean.txt"
            git -C "$work/bump-up" add -A
            git -C "$work/bump-up" commit -qm clean
            bump_old=$(git -C "$work/bump-up" rev-parse HEAD)
            new_repo "$work/bump"
            git -C "$work/bump" -c protocol.file.allow=always \
              submodule add -q "file://$work/bump-up" secrets
            git -C "$work/bump" commit -qm "add a clean submodule"
            bump_added=$(git -C "$work/bump" rev-parse HEAD)
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/bump-up/token.txt"
            git -C "$work/bump-up" add -A
            git -C "$work/bump-up" commit -qm "commit a credential in the submodule"
            bump_new=$(git -C "$work/bump-up" rev-parse HEAD)
            git -C "$work/bump/secrets" fetch -q origin main
            git -C "$work/bump/secrets" checkout -q "$bump_new"
            git -C "$work/bump" add secrets
            git -C "$work/bump" commit -qm "bump the gitlink"
            bump_tip=$(git -C "$work/bump" rev-parse HEAD)
            cd "$work/bump" && run_hook_range "$bump_added" "$bump_tip"
            expect_finding "bumped gitlink"
            printf '%s' "$hook_out" | grep -q "submodule pass scoped to --full-history $bump_new --not $bump_old" \
              || fail "bumped gitlink: the scoped submodule pass was not announced"

            # The other half of the same read: with the credential commit
            # already behind the pushed range's start, the pass must not
            # reach it again.
            echo "hook-gitleaks-guards: 34/39 a submodule commit behind the range is not rescanned"
            echo later > "$work/bump-up/later.txt"
            git -C "$work/bump-up" add -A
            git -C "$work/bump-up" commit -qm later
            bump_later=$(git -C "$work/bump-up" rev-parse HEAD)
            git -C "$work/bump/secrets" fetch -q origin main
            git -C "$work/bump/secrets" checkout -q "$bump_later"
            git -C "$work/bump" add secrets
            git -C "$work/bump" commit -qm "bump the gitlink past the credential"
            bump_later_tip=$(git -C "$work/bump" rev-parse HEAD)
            cd "$work/bump" && run_hook_range "$bump_tip" "$bump_later_tip"
            expect_clean "submodule commit behind the range"

            # What a two-point range cannot see: one commit bumps the gitlink
            # to a credential commit and a later one in the same push reverts
            # it, so the endpoints match and the pointer reads as unmoved.
            echo "hook-gitleaks-guards: 35/39 a gitlink bumped and reverted within one push is still scanned"
            git init -q --initial-branch=main "$work/revert-up"
            echo clean > "$work/revert-up/clean.txt"
            git -C "$work/revert-up" add -A
            git -C "$work/revert-up" commit -qm clean
            revert_old=$(git -C "$work/revert-up" rev-parse HEAD)
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/revert-up/token.txt"
            git -C "$work/revert-up" add -A
            git -C "$work/revert-up" commit -qm "commit a credential in the submodule"
            revert_leak=$(git -C "$work/revert-up" rev-parse HEAD)
            new_repo "$work/revert"
            git -C "$work/revert" -c protocol.file.allow=always \
              submodule add -q "file://$work/revert-up" secrets
            git -C "$work/revert/secrets" checkout -q "$revert_old"
            git -C "$work/revert" add secrets
            git -C "$work/revert" commit -qm "add the submodule at the clean commit"
            revert_added=$(git -C "$work/revert" rev-parse HEAD)
            git -C "$work/revert/secrets" checkout -q "$revert_leak"
            git -C "$work/revert" add secrets
            git -C "$work/revert" commit -qm "bump the gitlink to the credential commit"
            git -C "$work/revert/secrets" checkout -q "$revert_old"
            git -C "$work/revert" add secrets
            git -C "$work/revert" commit -qm "revert the gitlink back to the clean commit"
            revert_tip=$(git -C "$work/revert" rev-parse HEAD)
            cd "$work/revert" && run_hook_range "$revert_added" "$revert_tip"
            expect_finding "gitlink bumped and reverted within one push"

            # hook_impl.py reports the first pushed ref's pair only, so a
            # credential on a second local branch the same push carries lies
            # outside it.
            echo "hook-gitleaks-guards: 36/39 a second pushed branch outside the reported range is still scanned"
            new_repo "$work/multiref"
            multiref_base=$(git -C "$work/multiref" rev-parse HEAD)
            echo clean > "$work/multiref/clean.txt"
            git -C "$work/multiref" add -A
            git -C "$work/multiref" commit -qm "main: a clean commit"
            multiref_main=$(git -C "$work/multiref" rev-parse HEAD)
            git -C "$work/multiref" checkout -qb topic "$multiref_base"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/multiref/token.txt"
            git -C "$work/multiref" add -A
            git -C "$work/multiref" commit -qm "topic: a credential"
            git -C "$work/multiref" checkout -q main
            cd "$work/multiref" && run_hook_range "$multiref_base" "$multiref_main"
            expect_finding "second pushed branch outside the reported range"

            # No repository above has a tracking ref, so the exclusion half of
            # the scope has excluded nothing so far. A mirror's tracking ref
            # does not make a commit published at the push destination.
            echo "hook-gitleaks-guards: 37/39 a commit only a second remote holds is still scanned"
            new_repo "$work/remotes"
            remotes_base=$(git -C "$work/remotes" rev-parse HEAD)
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/remotes/token.txt"
            git -C "$work/remotes" add -A
            git -C "$work/remotes" commit -qm "commit a credential"
            remotes_leak=$(git -C "$work/remotes" rev-parse HEAD)
            git -C "$work/remotes" update-ref refs/remotes/mirror/main "$remotes_leak"
            cd "$work/remotes" && run_hook_range "$remotes_base" "$remotes_leak" origin
            expect_finding "commit only a second remote holds"

            # The other direction, and the one the speedup rests on: main
            # still reaches the credential through --branches, and only the
            # destination's own tracking ref excludes it again.
            echo "hook-gitleaks-guards: 38/39 a commit the push destination already holds is not rescanned"
            git -C "$work/remotes" update-ref refs/remotes/origin/main "$remotes_leak"
            git -C "$work/remotes" checkout -qb topic "$remotes_base"
            echo later > "$work/remotes/later.txt"
            git -C "$work/remotes" add -A
            git -C "$work/remotes" commit -qm later
            remotes_later=$(git -C "$work/remotes" rev-parse HEAD)
            cd "$work/remotes" && run_hook_range "$remotes_base" "$remotes_later" origin
            expect_clean "commit the push destination already holds"
            printf '%s' "$hook_out" | grep -q "superproject pass scoped to --full-history $remotes_later --branches --tags --not $remotes_base --remotes=origin," \
              || fail "commit the push destination already holds: the scope did not name the destination's tracking refs"

            # git hands the hook the URL when one is pushed to directly, and a
            # space in it would split inside --log-opts into a revision git log
            # rejects, which gitleaks still reports as "no leaks found".
            echo "hook-gitleaks-guards: 39/39 a push destination carrying a space still reads the range"
            cd "$work/remotes" && run_hook_range "$remotes_base" "$remotes_leak" "$work/my repo.git"
            expect_finding "push destination carrying a space"

            echo "hook-gitleaks-guards: manual checks exclude unchanged files and history"
            new_repo "$work/changed"
            cd "$work/changed"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > historical.txt
            git add historical.txt
            git commit -qm "historical fixture"
            echo modified > file.txt
            run_hook --changed
            expect_clean "unchanged credential excluded from manual scan"
            printf '%s' "$hook_out" | grep -q 'repository history is NOT scanned' \
              || fail "manual scope was not announced"

            echo "hook-gitleaks-guards: manual checks detect unstaged and untracked credentials"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > file.txt
            run_hook --changed
            expect_finding "unstaged credential"
            echo ordinary > file.txt
            changed_path=$'-new file\nwith newline.txt'
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$changed_path"
            run_hook --changed
            expect_finding "untracked credential with unusual filename"

            echo "hook-gitleaks-guards: staged credentials remain visible when worktree content differs"
            git add -- "$changed_path"
            echo ordinary > "$changed_path"
            run_hook --changed
            expect_finding "staged credential hidden by worktree"
            git add -- "$changed_path"
            run_hook --changed
            expect_clean "clean replacement in index and worktree"

            echo "hook-gitleaks-guards: staged credentials with pathspec or stage colons are scanned"
            for colon_path in ":token.txt" "1:token.txt"; do
              printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$colon_path"
              git --literal-pathspecs add -- "$colon_path"
              echo ordinary > "$colon_path"
              run_hook --changed
              expect_finding "staged credential in $colon_path"
              git --literal-pathspecs add -- "$colon_path"
              run_hook --changed
              expect_clean "clean replacement of $colon_path"
              git --literal-pathspecs rm -qf -- "$colon_path"
            done

            echo "hook-gitleaks-guards: deleted files and symlinks do not scan unchanged targets"
            git rm -q historical.txt
            ln -s "$work/changed/$changed_path" link.txt
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > "$work/symlink-target"
            ln -s "$work/symlink-target" outside.txt
            run_hook --changed
            expect_clean "deletion and symlinks"

            echo "hook-gitleaks-guards: manual checks cover changed submodule files"
            cd "$work/sub-leak"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > secrets/new-token.txt
            run_hook --changed
            expect_finding "untracked submodule credential"
            echo ordinary > secrets/new-token.txt
            run_hook --changed
            expect_clean "unchanged submodule history excluded"

            echo "hook-gitleaks-guards: manual scans refuse incomplete push environments"
            cd "$work/changed"
            PRE_COMMIT_REMOTE_NAME=origin run_hook --changed
            expect_finding "root push still scans committed history"

            echo "hook-gitleaks-guards: binary secrets are excluded from manual, push and audit scans"
            git init -q --initial-branch=main "$work/binary-up"
            printf '\0%s_%s\n' "$pat_prefix" "$pat_body" > "$work/binary-up/archive.dat"
            git -C "$work/binary-up" add archive.dat
            git -C "$work/binary-up" commit -qm "binary fixture"
            new_repo "$work/binary"
            git -C "$work/binary" -c protocol.file.allow=always \
              submodule add -q "file://$work/binary-up" secrets
            git -C "$work/binary" commit -qm "add binary submodule"
            binary_base=$(git -C "$work/binary" rev-parse HEAD)
            cd "$work/binary" && run_hook
            expect_clean "full audit skips binary secret content"
            printf '\0%s_%s\nchanged\n' "$pat_prefix" "$pat_body" > secrets/archive.dat
            git -C secrets add archive.dat
            run_hook --changed
            expect_clean "manual scan skips staged binary secret content"
            printf '\0%s_%s\nuntracked\n' "$pat_prefix" "$pat_body" > secrets/other.dat
            run_hook --changed
            expect_clean "manual scan skips untracked binary secret content"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > secrets/archive.dat
            run_hook --changed
            expect_finding "text worktree replacement of a staged binary"
            git -C secrets checkout -- archive.dat
            git -C secrets commit -qm "change binary blob"
            git add secrets
            git commit -qm "bump binary submodule"
            binary_tip=$(git rev-parse HEAD)
            run_hook_range "$binary_base" "$binary_tip"
            expect_clean "push scan skips binary secret content"
            printf '%s' "$hook_out" | grep -q 'scanning 0 unique changed file versions in secrets without patches' \
              || fail "binary push did not use the changed-file scanner"

            echo "hook-gitleaks-guards: submodule push detects text added and deleted before the tip"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > secrets/transient.txt
            git -C secrets add transient.txt
            git -C secrets commit -qm "transient text credential"
            git -C secrets rm -q transient.txt
            git -C secrets commit -qm "remove transient text credential"
            printf '%s_%s\n' "$pat_prefix" "$pat_body" > secrets/transient.txt
            git -C secrets add transient.txt
            git -C secrets commit -qm "repeat the same text version"
            git -C secrets rm -q transient.txt
            git -C secrets commit -qm "remove repeated text version"
            git add secrets
            git commit -qm "bump past transient text credential"
            transient_tip=$(git rev-parse HEAD)
            run_hook_range "$binary_tip" "$transient_tip"
            expect_finding "transient submodule text credential"
            printf '%s' "$hook_out" | grep -q 'scanning 1 unique changed file versions in secrets without patches' \
              || fail "transient push did not scan exactly its changed text content"

            echo "hook-gitleaks-guards: all history, push and changed-file fixtures passed"
            touch $out
          '';
    };
}
