{
  config,
  lib,
  metaOwner,
  ...
}:
let
  vscode = config.flake.lib.vscodeDark2026.hex;
in
{
  flake.homeManagerModules.base =
    {
      config,
      pkgs,
      osConfig,
      ...
    }:
    let
      onePassword = lib.attrByPath [ "programs" "1password-gui" "extended" ] {
        enable = false;
      } osConfig;
      githubUnsignedEmail = "github@unsigned.sh";
      githubUnsignedSigningKey = metaOwner.gitSigningPublicKey;
      gitAllowedSignersPath = "${config.xdg.configHome}/git/allowed_signers";

      # Home Manager defines git-maintenance@ only under both switches.
      maintenanceEnabled = config.programs.git.enable && config.programs.git.maintenance.enable;
      clearStaleMaintenanceLocks = pkgs.writeShellApplication {
        name = "git-maintenance-clear-stale-locks";
        runtimeInputs = [
          config.programs.git.package
          pkgs.psmisc
        ];
        text = ''
          repos=(${lib.escapeShellArgs config.programs.git.maintenance.repositories})
          for repo in "''${repos[@]}"; do
            lock="$(git -C "$repo" rev-parse --path-format=absolute --git-path objects/maintenance.lock)" || continue
            # git holds the lock open for its whole run.
            if [ -e "$lock" ] && ! fuser -s "$lock"; then
              echo "removing stale maintenance lock $lock" >&2
              rm -f "$lock"
            fi
          done
        '';
      };
    in
    {
      xdg.configFile."git/allowed_signers".text = ''
        ${githubUnsignedEmail} ${githubUnsignedSigningKey}
      '';

      systemd.user.services = lib.mkIf maintenanceEnabled {
        "git-maintenance@".Service = {
          # maintenance run skips silently while a leftover lock exists.
          ExecStartPre = lib.getExe clearStaleMaintenanceLocks;
          Slice = "background.slice";
          IOSchedulingClass = "idle";
        };
      };

      programs = {
        # Enabled by modules/git/home.nix while the git row is on.
        git = lib.mkMerge [
          # Base git configuration
          {
            # Git configuration settings
            settings = {
              # Common aliases for faster workflow
              alias = {
                # Status and info
                st = "status";
                s = "status --short";

                # Branching
                br = "branch";
                co = "checkout";
                cob = "checkout -b";

                # Committing
                ci = "commit";
                cia = "commit --amend";
                cim = "commit -m";

                # Diff
                d = "diff";
                dc = "diff --cached";
                ds = "diff --stat";

                # Log
                l = "log --oneline";
                ll = "log --graph --pretty=format:'%Cred%h%Creset -%C(yellow)%d%Creset %s %Cgreen(%cr) %C(bold blue)<%an>%Creset' --abbrev-commit";
                lg = "log --graph --oneline --decorate --all";

                # Remotes
                f = "fetch";
                fa = "fetch --all";
                p = "push";
                pf = "push --force-with-lease";
                pl = "pull";
                plr = "pull --rebase";

                # Rebasing
                rb = "rebase";
                rbi = "rebase -i";
                rbc = "rebase --continue";
                rba = "rebase --abort";

                # Stash
                sta = "stash";
                stp = "stash pop";
                stl = "stash list";

                # Misc
                cl = "clone";
                sw = "switch";
                swc = "switch -c";
              };

              # Core settings
              core = {
                # editor uses $EDITOR env var (set via default-apps.nix)
                whitespace = "trailing-space,space-before-tab";
              };

              # Diff tool uses $DIFFPROG env var (set via default-apps.nix)
              diff.tool = "diffprog";
              difftool.diffprog.cmd = "\${DIFFPROG:-nvim -d} \"$LOCAL\" \"$REMOTE\"";
              difftool.prompt = false;

              # Pull settings
              pull.rebase = false;

              # Push settings
              push.default = "simple";
              push.autoSetupRemote = true;
              remote.pushDefault = "origin";

              # Color settings
              color.ui = true;

              # Diff settings
              diff = {
                algorithm = "histogram";
                colorMoved = "default";
              };

              # Init settings
              init.defaultBranch = "main";

              # Merge settings
              merge.conflictStyle = "zdiff3";

              # Rebase settings
              rebase.autoStash = true;

              # Only `git commit-graph write` reads this; gc and fetch writes keep filters a graph already has.
              commitGraph.changedPaths = true;

              # Scheduled `git maintenance run` runs no tasks until a strategy is set.
              maintenance.strategy = "geometric";
            };

            # Linked worktrees match too.
            includes =
              map
                (url: {
                  condition = "hasconfig:remote.*.url:${url}";
                  contents.feature.manyFiles = true;
                })
                [
                  "https://github.com/*/nixpkgs"
                  "https://github.com/*/nixpkgs.git"
                ]
              # Clones of this repository run its tracked hooks. So does a fork
              # with this repository as a second remote, such as the upstream
              # that gh adds: clone one you don't trust with --no-upstream.
              # A branch runs its own hooks: check out an outside pull request
              # with git -c core.hooksPath=/dev/null.
              ++
                map
                  (url: {
                    condition = "hasconfig:remote.*.url:${url}";
                    contents.core.hooksPath = "scripts/hooks/git";
                  })
                  [
                    "https://github.com/[Bb]ad3r/nixos"
                    "https://github.com/[Bb]ad3r/nixos.git"
                    "git@github.com:[Bb]ad3r/nixos"
                    "git@github.com:[Bb]ad3r/nixos.git"
                  ];

            # LFS configuration
            lfs = {
              enable = true;
              skipSmudge = false;
            };

            # Global gitignore
            ignores = [
              # OS files
              ".DS_Store"
              "Thumbs.db"

              # Editor files
              "*~"
              "*.swp"
              "*.swo"
              ".*.sw?"
              ".vscode/"
              ".idea/"

              # Build artifacts
              "*.o"
              "*.so"
              "*.a"
              "*.dylib"

              # Nix
              "result"
              "result-*"

              # Misc
              ".envrc.local"
              ".direnv/"
            ];
          }

          # User identity from owner profile
          {
            settings.user = {
              inherit (metaOwner.git) name;
              email = githubUnsignedEmail;
            };
          }

          # SSH commit and tag signing through 1Password.
          (lib.mkIf onePassword.enable {
            signing = {
              key = githubUnsignedSigningKey;
              signByDefault = true;
              format = "ssh";
              signer = lib.getExe' onePassword.package "op-ssh-sign";
            };
          })

          # Verification runs ssh-keygen, so it needs no 1Password.
          {
            settings.gpg.ssh.allowedSignersFile = gitAllowedSignersPath;
          }
        ];

        delta = {
          enable = true;
          # Sets core.pager and interactive.diffFilter.
          enableGitIntegration = true;
          options = {
            navigate = true;
            light = false;
            side-by-side = false;
            line-numbers = true;
            # PAGER is bat, which hides less from navigate.
            pager = "less --RAW-CONTROL-CHARS --quit-if-one-screen";
            # Stylix's bat theme.
            syntax-theme = "base16-stylix";
            minus-style = "syntax ${vscode."diffEditor.removedLineBackground"}";
            minus-emph-style = "syntax ${vscode."diffEditor.removedTextBackground"}";
            plus-style = "syntax ${vscode."diffEditor.insertedLineBackground"}";
            plus-emph-style = "syntax ${vscode."diffEditor.insertedTextBackground"}";
          };
        };
      };
    };
}
