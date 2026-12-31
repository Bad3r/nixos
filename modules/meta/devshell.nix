{ inputs, ... }:
{
  # modules/apps/pentesting-devshell/package.nix also relies on this import for make-shells.
  imports = [ inputs.make-shell.flakeModules.default ];
  perSystem =
    {
      pkgs,
      config,
      lib,
      ...
    }:
    {
      # Use make-shells pattern for better modularity
      make-shells.default = {
        packages =
          let
            ghActionsRun = pkgs.writeShellApplication {
              name = "gh-actions-run";
              text = builtins.readFile ./_gh-actions-run.sh;
            };
            ghActionsList = pkgs.writeShellApplication {
              name = "gh-actions-list";
              text = ''
                set -euo pipefail
                if [ ! -d .github/workflows ]; then
                  echo "No workflows found at .github/workflows" >&2
                  exit 1
                fi
                exec act -W .github/workflows -P ubuntu-latest=ghcr.io/catthehacker/ubuntu:act-24.04 -l
              '';
            };
          in
          lib.unique (
            (with pkgs; [
              config.packages.formatter-toolchain
              nixd # Nix LSP
              nix-tree
              nix-diff
              zsh
              jq
              ripgrep
              config.pre-commit.settings.package

              # Direct linting/formatting/security tools
              deadnix
              statix
              typos
              gitleaks
              yamllint

              # Custom project hooks
              config.packages."hook-statix"
              config.packages."hook-nix-parse"
              config.packages."hook-docs-style"
              config.packages."hook-apps-catalog-sync"
              config.packages."hook-build-sh-completion-sync"
              config.packages."hook-mcp-docs-sync"
              config.packages."hook-gitleaks"
              config.packages."hook-luacheck"
              config.packages."hook-pre-commit-config-sync"

              age
              sops
              ssh-to-age
              ssh-to-pgp
              ghActionsRun
              ghActionsList
              config.packages.prune-old-stashes
              config.packages.generation-manager
            ])
            ++ config.pre-commit.settings.enabledPackages
          );

        # No treefmt cache wiring here: treefmt reads no TREEFMT_* variable and
        # derives its own db as xdg.CacheFile("treefmt/eval-cache/" +
        # sha256(treeRoot) + ".db") (walk/cache/cache.go Path), so every tree
        # root is already isolated and a worktree cannot reach another's cache.
        shellHook =
          let
            prekBin = lib.getExe config.pre-commit.settings.package;
            # prek run reads only ./.pre-commit-config.yaml unless told otherwise.
            prekRun = pkgs.writeShellApplication {
              name = "prek";
              runtimeInputs = [ pkgs.git ];
              text = ''
                if [ "''${1-}" = run ]; then
                  for arg in "$@"; do
                    case "$arg" in
                    -c | --config | --config=*) exec ${prekBin} "$@" ;;
                    esac
                  done
                  shift
                  exec ${prekBin} run --config "$(git rev-parse --show-toplevel)/${config.pre-commit.settings.configPath}" "$@"
                fi
                exec ${prekBin} "$@"
              '';
            };
            prekShims = pkgs.symlinkJoin {
              name = "prek-devshell-shims";
              paths = [ prekRun ];
              postBuild = ''
                ln -s prek "$out/bin/pre-commit"
              '';
            };
          in
          ''
              ${config.pre-commit.shellHook}
              export PATH=${prekShims}/bin:$PATH

            repo_root="$(git rev-parse --show-toplevel 2>/dev/null || true)"
            if [ -n "''${repo_root}" ] && [ -x "''${repo_root}/scripts/hooks/sync-pre-commit-hooks.sh" ]; then
              "''${repo_root}/scripts/hooks/sync-pre-commit-hooks.sh"
            fi
            if [ -n "''${repo_root}" ] && [ -x "''${repo_root}/scripts/hooks/install-git-hooks.sh" ]; then
              "''${repo_root}/scripts/hooks/install-git-hooks.sh"
            fi
          '';
      };
    };
}
