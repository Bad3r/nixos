# Runs the shell test suites under tests/ as flake checks. Without this nothing
# executes them: their whole value is mutation-regression against the scripts
# they guard, which lapses silently on the first refactor otherwise.
#
# Registering here is necessary but not sufficient: `nix flake check --no-build`
# and the CI "Check flake" step only force each check's drvPath. The "Run
# runtime check suites" step in .github/workflows/check.yml builds these by
# name, which is what actually executes them: it selects on the script-tests-
# prefix or on passthru.runtimeCheck, so anything named here is picked up
# without a workflow edit. Pull requests build only the checks whose inputs
# changed, listed in RUNTIME_CHECK_RULES in
# .github/scripts/check-compliance-scope.py; a suite missing there runs on
# every pull request that evaluates the flake.
{ config, nixosAppHelpers, ... }:
let
  nixosConfigurations = config.flake.nixosConfigurations;
  # Each suite resolves its subject relative to its own directory, so `dest` is
  # the path under the build root that the harness expects to find. A subject
  # that is a flake package rather than a file in the tree goes in `packages`,
  # which puts it on the suite's PATH.
  #
  # extraInputs declares every external the harness or its subjects invoke past
  # the bash/coreutils/git floor below. stdenv puts gnused, gnugrep and gawk on
  # PATH regardless, so an omission of those three passes here and fails only
  # wherever the script runs without them; util-linux and jq are the ones that
  # break the check itself. Declaring all of them keeps the list a readable
  # inventory of what a suite needs rather than of what stdenv forgot.
  suites = {
    nh-thin-generations = {
      dir = ../../tests/nh-thin-generations;
      subjects = [ ];
      packages = _: [ nixosConfigurations.songbird.config.system.build.nh-thin-generations ];
      extraInputs = pkgs: [ pkgs.nixVersions.latest ];
    };
    fdf = {
      dir = ../../tests/fdf;
      subjects = [ ];
      packages =
        { pkgs, ... }:
        [
          (pkgs.callPackage ../../packages/fdf {
            # fzf needs a terminal, so this one only returns what a test asks for.
            fzf = pkgs.writeShellScriptBin "fzf" ''
              printf "''${FZF_OUTPUT-}"
              exit "''${FZF_STATUS-0}"
            '';
          })
        ];
      extraInputs = _: [ ];
    };
    rip = {
      dir = ../../tests/rip;
      subjects = [ ];
      packages = { pkgs, ... }: [ (pkgs.callPackage ../../packages/rip { }) ];
      extraInputs = pkgs: [
        pkgs.trash-cli
        pkgs.gnugrep
      ];
    };
    cp-progress = {
      dir = ../../tests/cp-progress;
      subjects = [ ];
      packages = { pkgs, ... }: [ (pkgs.callPackage ../../packages/cp-progress { }) ];
      extraInputs = pkgs: [ pkgs.python3 ];
    };
    display-hotplug = {
      dir = ../../tests/display-hotplug;
      subjects = [
        {
          src = ../../modules/apps/i3wm/_display-hotplug.py;
          dest = "modules/apps/i3wm/_display-hotplug.py";
        }
      ];
      extraInputs = pkgs: [ pkgs.python3 ];
    };
    git-fork-reset = {
      dir = ../../tests/git-fork-reset;
      subjects = [
        {
          src = ../../modules/apps/_git-fork-reset.sh;
          dest = "modules/apps/_git-fork-reset.sh";
        }
      ];
      extraInputs = pkgs: [ pkgs.gnugrep ];
    };
    rip-expire-trash = {
      dir = ../../tests/rip-expire-trash;
      subjects = [ ];
      packages = _: [ nixosConfigurations.songbird.config.programs.rip.extended.expirePackage ];
      extraInputs = pkgs: [
        pkgs.trash-cli
        pkgs.gnugrep
        pkgs.gnused
        pkgs.util-linux
      ];
    };
    codex-git-placeholder = {
      dir = ../../tests/codex-git-placeholder;
      subjects = [ ];
      packages =
        { pkgs, ... }:
        [
          (pkgs.writeShellScriptBin "codex-git-placeholder-test-subject" ''
            sed "s|^folders=.*|folders=(\"$TEST_ROOT\"/{leftover,new,repository,linked,mounted,none})|" ${nixosConfigurations.songbird.config.systemd.services.codex-git-placeholder-cleanup.serviceConfig.ExecStart} | bash
          '')
        ];
      extraInputs = pkgs: [
        pkgs.gnused
        pkgs.procps
        pkgs.util-linux
      ];
    };
    agents-scratch-sweep = {
      dir = ../../tests/agents-scratch-sweep;
      subjects = [ ];
      packages =
        { pkgs, ... }:
        [
          (pkgs.writeShellScriptBin "agents-scratch-sweep-test-subject" ''
            sed -e "s|^scratch=.*|scratch=$SCRATCH_ROOT|" -e "s|[^ ]*/\.claude/sessions|$HOME/.claude/sessions|" ${nixosConfigurations.songbird.config.systemd.services.agents-scratch-sweep.serviceConfig.ExecStart} | bash
          '')
        ];
      extraInputs = pkgs: [
        pkgs.findutils
        pkgs.gnugrep
        pkgs.gnused
        pkgs.python3
      ];
    };
    apps-catalog-sync = {
      dir = ../../tests/apps-catalog-sync;
      subjects = [
        {
          src = ./hooks/_apps-catalog-sync.sh;
          dest = "modules/meta/hooks/_apps-catalog-sync.sh";
        }
      ];
      extraInputs = pkgs: [
        pkgs.gnugrep
        pkgs.gnused
        pkgs.gawk
        pkgs.findutils
      ];
    };
    backup-guard = {
      dir = ../../tests/backup-guard;
      subjects = [
        {
          src = ../../modules/agents/hooks/backup-guard.py;
          dest = "modules/agents/hooks/backup-guard.py";
        }
      ];
      extraInputs = pkgs: [
        (pkgs.python3.withPackages (ps: [
          ps.hypothesis
          ps.tree-sitter
          ps.tree-sitter-bash
        ]))
      ];
    };
    i3-window-rules = {
      dir = ../../tests/i3-window-rules;
      subjects = [
        {
          src = ../../modules/apps/i3wm/_process-window-rules.py;
          dest = "modules/apps/i3wm/_process-window-rules.py";
        }
      ];
      extraInputs = pkgs: [
        pkgs.i3
        pkgs.xorg-server
        (pkgs.python3.withPackages (ps: [
          ps.i3ipc
          ps.python-xlib
        ]))
      ];
    };
    git-mirror-sync = {
      dir = ../../tests/git-mirror-sync;
      subjects = [ ];
      packages =
        { pkgs, ... }:
        let
          mkStampGuard = import ../../modules/git/_mirror-root-stamp-guard.nix;
        in
        [
          (import ../../modules/git/_mirror-sync-repo.nix { inherit pkgs mkStampGuard; })
          (import ../../modules/git/_firefox-docs-builder.nix {
            inherit pkgs mkStampGuard;
            inherit (pkgs) lib;
            mirrorRoot = ".";
            stampName = ".test-root-stamp";
            firefoxDocs = {
              repoPath = ".";
              outputRoot = ".";
              lockPath = "./firefox.lock";
              format = "html";
              maxRevisions = 3;
              archive = false;
              jobs = null;
              disableWarningsCheck = true;
              verbose = false;
              noAutodoc = true;
              path = null;
              linkcheck = false;
            };
          })
        ];
      extraInputs = pkgs: [
        pkgs.findutils
        pkgs.gnugrep
        pkgs.gnused
      ];
    };
    duplicati-r2-repair = {
      dir = ../../tests/duplicati-r2-repair;
      subjects = [
        {
          src = ../../scripts/duplicati-r2-repair.sh;
          dest = "scripts/duplicati-r2-repair.sh";
        }
      ];
      extraInputs = pkgs: [
        pkgs.jq
        pkgs.gnused
        pkgs.gnugrep
        pkgs.diffutils
        pkgs.util-linux
        pkgs.duplicati
      ];
      packages = { pkgs, ... }: [
        (pkgs.runCommand "duplicati-r2-backup-test-subject" { } ''
          mkdir -p "$out/bin"
          cp ${nixosConfigurations.songbird.config.services.duplicati-r2.backupPackage}/bin/duplicati-r2-backup "$out/bin/duplicati-r2-backup-test-subject"
        '')
      ];
    };
    duplicati-r2-restore = {
      dir = ../../tests/duplicati-r2-restore;
      subjects = [
        {
          src = ../../scripts/duplicati/duplicati-r2-restore.sh;
          dest = "scripts/duplicati/duplicati-r2-restore.sh";
        }
      ];
      extraInputs = pkgs: [
        pkgs.findutils
        pkgs.gawk
        pkgs.gnugrep
        pkgs.hostname
        pkgs.jq
        pkgs.python3
        pkgs.sqlite
        pkgs.util-linux
      ];
    };
    duplicati-r2-generator = {
      dir = ../../tests/duplicati-r2-generator;
      subjects = [ ];
      extraInputs = pkgs: [
        pkgs.jq
        pkgs.gnused
        pkgs.gnugrep
      ];
      packages = { pkgs, ... }: [
        (pkgs.runCommand "duplicati-r2-generator-test-subject" { } ''
          mkdir -p "$out/bin"
          cp ${nixosConfigurations.songbird.config.services.duplicati-r2.generatorPackage}/bin/duplicati-r2-generate-units "$out/bin/duplicati-r2-generator-test-subject"
        '')
      ];
    };
    duplicati-r2-units = {
      dir = ../../tests/duplicati-r2-units;
      subjects = [ ];
      extraInputs = pkgs: [
        pkgs.jq
        pkgs.gnused
        pkgs.gnugrep
        pkgs.util-linux
        pkgs.duplicati
      ];
      packages =
        { pkgs, ... }:
        let
          cfg = nixosConfigurations.songbird.config.services.duplicati-r2;
        in
        [
          (pkgs.runCommand "duplicati-r2-units-test-subjects" { } ''
            mkdir -p "$out/bin"
            cp ${cfg.backupPackage}/bin/duplicati-r2-backup "$out/bin/duplicati-r2-backup-test-subject"
            cp ${cfg.verifyPackage}/bin/duplicati-r2-verify "$out/bin/duplicati-r2-verify-test-subject"
          '')
        ];
    };
    install-fork-sync-workflow = {
      dir = ../../tests/install-fork-sync-workflow;
      subjects = [
        {
          src = ../../scripts/install-fork-sync-workflow.sh;
          dest = "scripts/install-fork-sync-workflow.sh";
        }
      ];
      extraInputs = pkgs: [
        pkgs.jq
        pkgs.gnugrep
      ];
    };
    prune-old-stashes = {
      dir = ../../tests/prune-old-stashes;
      subjects = [
        {
          src = ../../scripts/prune-old-stashes.sh;
          dest = "scripts/prune-old-stashes.sh";
        }
      ];
      extraInputs = pkgs: [ pkgs.util-linux ];
    };
    prune-stale-worktrees = {
      dir = ../../tests/prune-stale-worktrees;
      subjects = [
        {
          src = ../../scripts/prune-stale-worktrees.sh;
          dest = "scripts/prune-stale-worktrees.sh";
        }
        {
          src = ../../scripts/git-worktree-remove-safe.sh;
          dest = "scripts/git-worktree-remove-safe.sh";
        }
      ];
      extraInputs = pkgs: [
        pkgs.util-linux
        pkgs.jq
        pkgs.findutils
        pkgs.gnused
      ];
    };
    git-worktree-remove-safe = {
      dir = ../../tests/git-worktree-remove-safe;
      subjects = [
        {
          src = ../../scripts/git-worktree-remove-safe.sh;
          dest = "scripts/git-worktree-remove-safe.sh";
        }
      ];
      extraInputs = pkgs: [ pkgs.gnused ];
    };
    sss-nix-repair = {
      dir = ../../tests/sss-nix-repair;
      subjects = [ ];
      extraInputs = pkgs: [
        pkgs.nixVersions.latest
        pkgs.gnugrep
      ];
      packages = { pkgs, ... }: [ (pkgs.callPackage ../../packages/sss-nix-repair { }) ];
    };
    updater-lib = {
      dir = ../../tests/updater-lib;
      subjects = [
        {
          src = ../../scripts/updater/__init__.py;
          dest = "scripts/updater/__init__.py";
        }
        {
          src = ../../scripts/updater/deps.py;
          dest = "scripts/updater/deps.py";
        }
        {
          src = ../../scripts/updater/hash.py;
          dest = "scripts/updater/hash.py";
        }
        {
          src = ../../scripts/updater/hashes_file.py;
          dest = "scripts/updater/hashes_file.py";
        }
        {
          src = ../../scripts/updater/http.py;
          dest = "scripts/updater/http.py";
        }
        {
          src = ../../scripts/updater/nix.py;
          dest = "scripts/updater/nix.py";
        }
        {
          src = ../../scripts/updater/platforms.py;
          dest = "scripts/updater/platforms.py";
        }
        {
          src = ../../scripts/updater/version.py;
          dest = "scripts/updater/version.py";
        }
      ];
      extraInputs = pkgs: [ pkgs.python3 ];
    };
    pre-commit-config-sync = {
      dir = ../../tests/pre-commit-config-sync;
      subjects = [
        {
          src = ./hooks/_pre-commit-config-sync.sh;
          dest = "modules/meta/hooks/_pre-commit-config-sync.sh";
        }
      ];
      extraInputs = pkgs: [ pkgs.gnugrep ];
    };
    sync-pre-commit-hooks = {
      dir = ../../tests/sync-pre-commit-hooks;
      subjects = [
        {
          src = ../../scripts/hooks/sync-pre-commit-hooks.sh;
          dest = "scripts/hooks/sync-pre-commit-hooks.sh";
        }
        {
          src = ../../scripts/hooks/install-git-hooks.sh;
          dest = "scripts/hooks/install-git-hooks.sh";
        }
      ];
      extraInputs = pkgs: [
        pkgs.prek
        pkgs.gnugrep
        pkgs.diffutils
      ];
    };
    update-gecko-userscripts = {
      dir = ../../tests/update-gecko-userscripts;
      subjects =
        map
          (dest: {
            inherit dest;
            src = ../.. + "/${dest}";
          })
          [
            "flake.nix"
            "scripts/update-gecko-userscripts.py"
            "modules/browsers/_gecko-nixpkgs-review-gha.user.js"
            "modules/browsers/_gecko-userscripts.json"
            "scripts/updater/__init__.py"
            "scripts/updater/deps.py"
            "scripts/updater/hash.py"
            "scripts/updater/hashes_file.py"
            "scripts/updater/http.py"
            "scripts/updater/nix.py"
            "scripts/updater/platforms.py"
            "scripts/updater/version.py"
          ];
      extraInputs = pkgs: [ pkgs.python3 ];
    };
    run-packages-updaters = {
      dir = ../../tests/run-packages-updaters;
      subjects = [
        {
          src = ../../scripts/run-packages-updaters.sh;
          dest = "scripts/run-packages-updaters.sh";
        }
      ];
      extraInputs = _: [ ];
    };
    # The updater against a mocked release list: a browser build with no
    # paired launcher yet is skipped, so run-packages-updaters goes on.
    camoucat-update = {
      dir = ../../tests/camoucat-update;
      subjects = [
        {
          src = ../../packages/camoucat/update.py;
          dest = "packages/camoucat/update.py";
        }
        {
          src = ../../packages/camoucat/default.nix;
          dest = "packages/camoucat/default.nix";
        }
        {
          src = ../../scripts/updater_bootstrap.py;
          dest = "scripts/updater_bootstrap.py";
        }
        {
          src = ../../scripts/updater/__init__.py;
          dest = "scripts/updater/__init__.py";
        }
        {
          src = ../../scripts/updater/deps.py;
          dest = "scripts/updater/deps.py";
        }
        {
          src = ../../scripts/updater/hash.py;
          dest = "scripts/updater/hash.py";
        }
        {
          src = ../../scripts/updater/hashes_file.py;
          dest = "scripts/updater/hashes_file.py";
        }
        {
          src = ../../scripts/updater/http.py;
          dest = "scripts/updater/http.py";
        }
        {
          src = ../../scripts/updater/nix.py;
          dest = "scripts/updater/nix.py";
        }
        {
          src = ../../scripts/updater/platforms.py;
          dest = "scripts/updater/platforms.py";
        }
        {
          src = ../../scripts/updater/version.py;
          dest = "scripts/updater/version.py";
        }
      ];
      extraInputs = pkgs: [ pkgs.python3 ];
    };
    flameshot = {
      dir = ../../tests/flameshot;
      subjects = [ ];
      packages =
        { pkgs, ... }:
        let
          fragment = import ../../tests/flameshot/screenshot-dir.nix {
            pictures = "/fixture/Family's Photos";
            inherit (pkgs) lib;
          };
        in
        [
          (pkgs.writeShellScriptBin "flameshot-screenshot-dir-fragment" ''
            cat ${pkgs.writeText "flameshot-fragment.sh" fragment}
          '')
        ];
      extraInputs = _: [ ];
    };
    restringer-update = {
      dir = ../../tests/restringer-update;
      subjects =
        map
          (dest: {
            inherit dest;
            src = ../.. + "/${dest}";
          })
          [
            "packages/restringer/update.py"
            "packages/restringer/default.nix"
            "scripts/updater_bootstrap.py"
            "scripts/updater/__init__.py"
            "scripts/updater/deps.py"
            "scripts/updater/hash.py"
            "scripts/updater/hashes_file.py"
            "scripts/updater/http.py"
            "scripts/updater/nix.py"
            "scripts/updater/platforms.py"
            "scripts/updater/version.py"
          ];
      extraInputs = pkgs: [ pkgs.python3 ];
    };
    flake-ref = {
      dir = ../../tests/flake-ref;
      subjects = [
        {
          src = ../../scripts/lib/flake-ref.sh;
          dest = "scripts/lib/flake-ref.sh";
        }
      ];
      # Neither the subject nor the suite runs an external.
      extraInputs = _: [ ];
    };
    generation-manager = {
      dir = ../../tests/generation-manager;
      subjects = [ ];
      packages = { config, ... }: [ config.packages.generation-manager ];
      extraInputs = pkgs: [
        pkgs.gnugrep
        pkgs.gnused
      ];
    };
    spwn = {
      dir = ../../tests/spwn;
      subjects = [ ];
      # The wrapper itself, because it decides on the PATH of the command.
      packages =
        { pkgs, ... }:
        (pkgs.lib.evalModules {
          specialArgs = { inherit pkgs; };
          modules = [
            (nixosAppHelpers.getApp "spwn")
            {
              options.environment.systemPackages = pkgs.lib.mkOption { };
              config.programs.spwn.extended.enable = true;
            }
          ];
        }).config.environment.systemPackages;
      extraInputs = pkgs: [
        pkgs.gnugrep
        pkgs.gnused
      ];
    };
    secrets-guard = {
      dir = ../../tests/secrets-guard;
      subjects = [
        {
          src = ../../scripts/lib/secrets-guard.sh;
          dest = "scripts/lib/secrets-guard.sh";
        }
      ];
      extraInputs = pkgs: [
        pkgs.gnugrep
        pkgs.gawk
        pkgs.gnused
      ];
    };
    post-checkout = {
      dir = ../../tests/post-checkout;
      subjects = [
        {
          src = ../../scripts/hooks/git/post-checkout;
          dest = "scripts/hooks/git/post-checkout";
        }
      ];
      extraInputs = pkgs: [ pkgs.gnugrep ];
    };
    pr-comments-mgmt = {
      dir = ../../tests/pr-comments-mgmt;
      subjects = [
        {
          src = ../../scripts/gh-cli/pr-comments-mgmt.sh;
          dest = "scripts/gh-cli/pr-comments-mgmt.sh";
        }
      ];
      extraInputs = pkgs: [ pkgs.jq ];
    };
    ci-check-compliance-scope = {
      dir = ../../tests/ci-check-compliance-scope;
      subjects = [
        {
          src = ../../.github/scripts/check-compliance-scope.py;
          dest = ".github/scripts/check-compliance-scope.py";
        }
      ];
      extraInputs = pkgs: [ pkgs.python3 ];
    };
    ci-gh-read = {
      dir = ../../tests/ci-gh-read;
      subjects =
        map
          (name: {
            src = ../../.github/actions/gh-read + "/${name}";
            dest = ".github/actions/gh-read/${name}";
          })
          [
            "gh-guard.sh"
            "gh-read.sh"
          ];
      extraInputs = pkgs: [
        pkgs.gnugrep
        pkgs.jq
      ];
    };
    ci-upstream-tracker = {
      dir = ../../tests/ci-upstream-tracker;
      subjects = [
        {
          src = ../../.github/scripts/upstream-tracker.sh;
          dest = ".github/scripts/upstream-tracker.sh";
        }
      ];
      extraInputs = pkgs: [
        pkgs.jq
        pkgs.gnused
      ];
    };
    direnv = {
      dir = ../../tests/direnv;
      subjects = [ ];
      packages =
        { pkgs, ... }:
        let
          stdlib = import ../../tests/direnv/stdlib.nix;
        in
        [
          (pkgs.writeShellScriptBin "direnv-stdlib-fixture" ''
            cat ${pkgs.writeText "direnv-stdlib.sh" stdlib}
          '')
        ];
      extraInputs = _: [ ];
    };
    python-docs-publisher = {
      dir = ../../tests/python-docs-publisher;
      subjects = [ ];
      packages =
        { pkgs, ... }:
        let
          curlStub = pkgs.writeShellApplication {
            name = "curl";
            runtimeInputs = [ pkgs.coreutils ];
            text = ''
              case "''${PYTHON_DOCS_CURL_MODE:-truncated}" in
                truncated)
                  printf '%s\n' 'Python 3.14 Documentation'
                  printf '%s\n' 'curl: (18) transfer closed with 4 bytes remaining' >&2
                  exit 18
                  ;;
                large)
                  printf '%s\n' 'Python 3.14 Documentation'
                  head -c 131072 /dev/zero | tr '\000' 'x'
                  ;;
                *)
                  printf 'unknown curl test mode: %s\n' "$PYTHON_DOCS_CURL_MODE" >&2
                  exit 2
                  ;;
              esac
            '';
          };
        in
        [
          (import ../../modules/git/_python-docs-publisher.nix {
            inherit (pkgs) lib;
            pkgs = pkgs // {
              curl = curlStub;
            };
            pythonDocs = {
              repoPath = "../repo";
              outputRoot = ".";
              versionUrl = "https://example.invalid/3/";
              maxRevisions = 3;
              lockPath = "git-mirror.lock";
            };
            mirrorRoot = ".";
            stampName = ".test-root-stamp";
            mkStampGuard =
              { rootRef, stampRef }:
              ''
                [ -n "${rootRef}" ]
                [ -n "${stampRef}" ]
              '';
          })
        ];
      extraInputs = _: [ ];
    };
    docs-style = {
      dir = ../../tests/docs-style;
      # The hook reads the phrase list from the tree at run time, so the list
      # is a subject: a pattern grep -E rejects fails here, not on the next
      # commit.
      subjects = [
        {
          src = ../../docs/technical-writing/banned-phrases.txt;
          dest = "docs/technical-writing/banned-phrases.txt";
        }
      ];
      packages = { config, ... }: [ config.packages.hook-docs-style ];
      extraInputs = pkgs: [ pkgs.gnugrep ];
    };
    dnsleak = {
      dir = ../../tests/dnsleak;
      subjects = [ ];
      packages =
        { config, pkgs }:
        let
          resolvectlStub = pkgs.writeShellApplication {
            name = "resolvectl";
            text = ''
              case "$1" in
                status) cat "$DNSLEAK_STUBS/status" ;;
                query)
                  printf '%s\n' "$*" >"$DNSLEAK_STUBS/query.argv"
                  cat "$DNSLEAK_STUBS/answer"
                  ;;
                *) exit 64 ;;
              esac
            '';
          };
          curlStub = pkgs.writeShellApplication {
            name = "curl";
            text = ''
              url=''${!#}
              cat "$DNSLEAK_STUBS/''${url##*/}"
            '';
          };
        in
        [
          (config.packages.dnsleak.override {
            systemd = resolvectlStub;
            curl = curlStub;
          })
        ];
      extraInputs = pkgs: [ pkgs.gnugrep ];
    };
    kernel-reboot-required = {
      dir = ../../tests/kernel-reboot-required;
      subjects = [
        {
          src = ../../scripts/check-kernel-reboot-required.sh;
          dest = "scripts/check-kernel-reboot-required.sh";
        }
      ];
      extraInputs = pkgs: [
        pkgs.findutils
        pkgs.python3
      ];
    };
    kitty-ssh-url-handler = {
      dir = ../../tests/kitty-ssh-url-handler;
      subjects = [ ];
      packages =
        { config, pkgs }:
        let
          kittyStub = pkgs.writeShellApplication {
            name = "kitty";
            text = ''
              : "''${KITTY_SSH_KITTY_LOG:?KITTY_SSH_KITTY_LOG is not set}"
              printf '%s\0' "$@" >>"$KITTY_SSH_KITTY_LOG"
            '';
          };
          notifyStub = pkgs.writeShellApplication {
            name = "notify-send";
            text = ''
              : "''${KITTY_SSH_NOTIFY_LOG:?KITTY_SSH_NOTIFY_LOG is not set}"
              printf '%s\0' "$@" >>"$KITTY_SSH_NOTIFY_LOG"
              if [ "''${KITTY_SSH_NOTIFY_FAIL:-0}" = 1 ]; then
                exit 1
              fi
            '';
          };
        in
        [
          (config.packages.kitty-ssh-url-handler.override {
            kitty = kittyStub;
            libnotify = notifyStub;
          })
        ];
      extraInputs = pkgs: [ pkgs.gnugrep ];
    };
    marktext = {
      dir = ../../tests/marktext;
      subjects = [
        {
          src = ../../modules/apps/marktext/_apply-settings.py;
          dest = "modules/apps/marktext/_apply-settings.py";
        }
      ];
      extraInputs = pkgs: [ pkgs.python3 ];
    };
    cache-coverage = {
      dir = ../../tests/cache-coverage;
      subjects = [
        {
          src = ../../scripts/cache-coverage.sh;
          dest = "scripts/cache-coverage.sh";
        }
        {
          src = ../../scripts/lib/secrets-guard.sh;
          dest = "scripts/lib/secrets-guard.sh";
        }
        {
          src = ../../scripts/lib/flake-ref.sh;
          dest = "scripts/lib/flake-ref.sh";
        }
      ];
      extraInputs = pkgs: [
        pkgs.nixVersions.latest
        pkgs.python3
        pkgs.jq
        pkgs.gnused
        pkgs.gawk
        pkgs.gnugrep
      ];
    };
    url-catalog-add = {
      dir = ../../tests/url-catalog-add;
      subjects = [
        {
          src = ../../scripts/url-catalog-add.py;
          dest = "scripts/url-catalog-add.py";
        }
      ];
      extraInputs = pkgs: [
        (pkgs.python3.withPackages (ps: [
          ps.ruamel-yaml
        ]))
      ];
    };
    usbguard-ensure-allow = {
      dir = ../../tests/usbguard-ensure-allow;
      subjects = [
        {
          src = ../../scripts/usbguard-ensure-allow.py;
          dest = "scripts/usbguard-ensure-allow.py";
        }
      ];
      extraInputs = pkgs: [ pkgs.python3 ];
    };
  };
in
{
  perSystem =
    {
      pkgs,
      lib,
      config,
      ...
    }:
    let
      wrapperInputsCheck =
        pkgs.runCommand "script-tests-prune-old-stashes-wrapper-inputs"
          {
            nativeBuildInputs = [ pkgs.git ];
          }
          ''
            prune_old_stashes=${config.packages.prune-old-stashes}

            export HOME="$PWD/home"
            mkdir -p "$HOME/repo"
            git -C "$HOME/repo" init -q -b main
            git -C "$HOME/repo" config user.email inputs@example.invalid
            git -C "$HOME/repo" config user.name "wrapper inputs check"
            : >"$HOME/repo/f"
            git -C "$HOME/repo" add f
            git -C "$HOME/repo" commit -q -m "initial commit"

            # A dry run reaches git, date and flock, which is the whole of
            # runtimeInputs. PATH is scrubbed so only the wrapper supplies them.
            cd "$HOME/repo"
            env -i \
              HOME="$HOME" \
              TMPDIR="$PWD" \
              XDG_RUNTIME_DIR="$PWD" \
              PATH=/nonexistent \
              "$prune_old_stashes"/bin/prune-old-stashes --age 1d
            touch "$out"
          '';

      cacheCoverageWrapperInputsCheck =
        pkgs.runCommand "script-tests-cache-coverage-wrapper-inputs"
          {
            nativeBuildInputs = [ pkgs.git ];
          }
          ''
            cache_coverage=${config.packages.cache-coverage}

            export HOME="$PWD/home"
            mkdir -p "$HOME/repo"
            git -C "$HOME/repo" init -q -b main
            git -C "$HOME/repo" config user.email inputs@example.invalid
            git -C "$HOME/repo" config user.name "wrapper inputs check"

            # The ten patterns secrets_guard_paths requires under the heading,
            # not the rest of the committed .gitignore: the parser fails
            # closed on a thinned block, so a shorter fixture would test that
            # branch instead of the scan.
            printf '%s\n' \
              '# Secrets safety (defense-in-depth)' \
              '*.agekey' '*.key' '*.pem' '*.p12' '*.pfx' \
              '.env' '.env.*' 'id_*' 'decrypted_*' '*.dec.*' \
              >"$HOME/repo/.gitignore"
            : >"$HOME/repo/flake.nix"
            : >"$HOME/repo/flake.lock"
            git -C "$HOME/repo" add .gitignore flake.nix flake.lock
            git -C "$HOME/repo" commit -q -m "initial commit"
            # Untracked and matched by id_*, so the scan has something to find.
            : >"$HOME/repo/id_ed25519"

            # --allow-dirty selects the path: ref, and the guard aborts before
            # the script reads flake.lock or calls nix, so this reaches grep,
            # awk and mktemp with no evaluation and no network. flake.nix and
            # flake.lock only have to exist to clear the checks ahead of it.
            #
            # PATH is scrubbed because writeShellApplication exports
            # "<runtimeInputs>:$PATH" rather than replacing it, so an ordinary
            # run resolves a dropped tool from whatever the caller carried. grep
            # went missing exactly that way until 0c10b942 caught it by hand,
            # and it is the worst one to lose: the guard used to skip its
            # discriminator silently rather than fail.
            #
            # Both a hit and an inoperative guard exit 2 here, since neither is
            # a coverage result, so the exit code alone cannot tell them apart;
            # stderr does.
            set +e
            env -i \
              HOME="$HOME" \
              TMPDIR="$PWD" \
              PATH=/nonexistent \
              "$cache_coverage"/bin/cache-coverage \
              --flake-dir "$HOME/repo" --allow-dirty \
              >stdout.log 2>stderr.log
            rc=$?
            set -e

            if [ "$rc" -ne 2 ]; then
              echo "expected exit 2 from the guard abort, got $rc" >&2
              cat stderr.log >&2
              exit 1
            fi
            if ! grep -q 'id_ed25519' stderr.log; then
              echo "the guard did not name the untracked probe, so the scan did not run to completion" >&2
              cat stderr.log >&2
              exit 1
            fi
            if grep -q 'the secrets guard cannot run' stderr.log; then
              echo "the guard reported itself inoperative instead of scanning" >&2
              cat stderr.log >&2
              exit 1
            fi
            touch "$out"
          '';
      # The docs-style suite runs the wrapper, but on a PATH that already
      # carries bash, coreutils, git and stdenv's gawk and grep, so an entry
      # dropped from its runtimeInputs leaves every case green while the hook
      # fails for a user whose ambient PATH lacks that tool.
      docsStyleWrapperInputsCheck =
        pkgs.runCommand "script-tests-docs-style-wrapper-inputs"
          {
            nativeBuildInputs = [ pkgs.git ];
          }
          ''
            docs_style=${config.packages.hook-docs-style}

            export HOME="$PWD/home"
            mkdir -p "$HOME/repo/docs/technical-writing"
            git -C "$HOME/repo" init -q -b main
            printf '%s\n' '\bfixture-phrase\b' >"$HOME/repo/docs/technical-writing/banned-phrases.txt"
            : >"$HOME/repo/docs/other.md"
            # A link and a backticked path reach realpath and the index
            # snapshot; the prose reaches every awk parser and the grep scan.
            printf '%s\n' '# Page' "" 'A [link](other.md) and `docs/other.md`.' >"$HOME/repo/docs/page.md"
            printf '%s\n' '# Bad' "" 'A [dead link](gone.md).' >"$HOME/repo/docs/bad.md"
            git -C "$HOME/repo" add docs

            # PATH is scrubbed so only the wrapper supplies its tools.
            cd "$HOME/repo"
            env -i \
              HOME="$HOME" \
              TMPDIR="$HOME" \
              PATH=/nonexistent \
              "$docs_style"/bin/hook-docs-style docs/page.md

            # Exit 0 alone cannot tell a full run from an early return through
            # is_exempt or the file check, both ahead of every awk call, so a
            # second run has to reach the parsers and report through them.
            rc=0
            env -i \
              HOME="$HOME" \
              TMPDIR="$HOME" \
              PATH=/nonexistent \
              "$docs_style"/bin/hook-docs-style docs/bad.md \
              2>stderr.log || rc=$?
            if [ "$rc" -ne 1 ]; then
              echo "expected exit 1 from the dead link, got $rc" >&2
              cat stderr.log >&2
              exit 1
            fi
            if ! grep -q 'docs/bad.md:3: relative link target does not resolve: gone.md' stderr.log; then
              echo "the hook exited 1 without reporting through its parsers" >&2
              cat stderr.log >&2
              exit 1
            fi
            touch "$out"
          '';

      # The minimum set named in secrets_guard_paths is the guard's coupling to
      # the committed .gitignore, and every other fixture that reaches the
      # parser is a hand-written copy of the block, so the suite passes whatever
      # .gitignore holds. Dropping or renaming one pattern there leaves the
      # suite green on its own copy; the guard then trips the minimum-set branch
      # on every real run and the documented way past it turns the control off.
      # This reads the committed file the guard actually parses.
      gitignoreContractCheck =
        pkgs.runCommand "script-tests-secrets-guard-gitignore-contract"
          {
            nativeBuildInputs = with pkgs; [
              bash
              coreutils
              git
              gnugrep
              gawk
            ];
          }
          ''
            gitignore=${../../.gitignore}
            secrets_guard=${../../scripts/lib/secrets-guard.sh}

            export HOME="$PWD/home"
            mkdir -p "$HOME" repo
            git -C repo init -q -b main
            git -C repo config user.email contract@example.invalid
            git -C repo config user.name "gitignore contract"
            cp "$gitignore" repo/.gitignore
            git -C repo add .gitignore
            git -C repo commit -q -m "the committed .gitignore"

            # One untracked probe per required pattern, plus the public key the
            # block negates: presence in the deny list is what the parser
            # asserts, and these assert the patterns still match something.
            touch repo/probe.agekey repo/probe.key repo/probe.pem \
              repo/probe.p12 repo/probe.pfx repo/.env repo/.env.local \
              repo/id_probe repo/id_probe.pub \
              repo/decrypted_probe.yaml repo/probe.dec.txt

            source "$secrets_guard"
            rc=0
            secrets_guard_paths repo >hits.bin 2>err.log || rc=$?
            if [ "$rc" -ne 0 ]; then
              echo "the guard could not parse the committed .gitignore (rc $rc); its minimum set and that file have diverged" >&2
              cat err.log >&2
              exit 1
            fi
            tr '\0' '\n' <hits.bin >hits.txt
            for probe in probe.agekey probe.key probe.pem probe.p12 probe.pfx \
              .env .env.local id_probe decrypted_probe.yaml probe.dec.txt; do
              if ! grep -qxF "$probe" hits.txt; then
                echo "the block no longer matches $probe, so a pattern the guard requires has changed meaning" >&2
                cat hits.txt >&2
                exit 1
              fi
            done
            if grep -qxF id_probe.pub hits.txt; then
              echo "the block's !id_*.pub negation no longer applies" >&2
              exit 1
            fi
            touch "$out"
          '';
    in
    {
      # The suites run the scripts directly with inputs supplied by this module,
      # so nothing they do exercises the wrapper's own runtimeInputs. Dropping
      # util-linux from it leaves every case passing while the wrapper fails at
      # the flock call for any user whose ambient PATH lacks it. The
      # cache-coverage wrapper carries the same exposure through the guard text
      # prepended to it, whose tools no suite reaches either, and the
      # docs-style wrapper through the PATH its suite runs on.
      checks = {
        script-tests-prune-old-stashes-wrapper-inputs = wrapperInputsCheck;
        script-tests-cache-coverage-wrapper-inputs = cacheCoverageWrapperInputsCheck;
        script-tests-docs-style-wrapper-inputs = docsStyleWrapperInputsCheck;
        script-tests-secrets-guard-gitignore-contract = gitignoreContractCheck;
      }
      // lib.mapAttrs' (
        name: suite:
        lib.nameValuePair "script-tests-${name}" (
          pkgs.runCommand "script-tests-${name}"
            {
              nativeBuildInputs =
                (with pkgs; [
                  bash
                  coreutils
                  git
                ])
                ++ suite.extraInputs pkgs
                ++ (suite.packages or (_: [ ])) { inherit config pkgs; };
            }
            ''
              mkdir -p tests
              cp -r ${suite.dir} tests/${name}
              ${lib.concatMapStringsSep "\n" (s: ''
                install -Dm755 ${s.src} ${s.dest}
              '') suite.subjects}
              ${lib.optionalString (suite.subjects != [ ]) ''
                # No /usr/bin/env in the build sandbox.
                patchShebangs ${lib.concatMapStringsSep " " (s: s.dest) suite.subjects}
              ''}
              export HOME="$PWD/home"
              mkdir -p "$HOME"
              bash tests/${name}/run.sh
              touch "$out"
            ''
        )
      ) suites;
    };
}
