_: {
  perSystem =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      # flake-checker injects numDaysOld as a scalar. CEL has() only accepts
      # field selectors, not bare variables.
      flakeCheckerCondition = builtins.concatStringsSep " " [
        "supportedRefs.contains(gitRef)"
        "&& numDaysOld < 30"
        "&& owner == 'Bad3r'"
      ];

      zizmorArgs = [
        "--no-progress"
        # Without it, a file that zizmor cannot parse is skipped.
        "--strict-collection"
        "."
      ];
      # The built-in filter omits composite actions and the config.
      zizmorFiles = "^\\.github/((workflows|actions)/.*|zizmor)\\.ya?ml$";
    in
    {
      # scripts/hooks/git/pre-commit builds this and lists its sources.
      packages.git-hooks = pkgs.writeShellApplication {
        name = "git-hooks";
        text = ''
          stage=$1
          shift
          exec ${lib.getExe config.pre-commit.settings.package} hook-impl \
            --config=${config.pre-commit.settings.configFile} --hook-type="$stage" -- "$@"
        '';
      };

      pre-commit = {
        # Custom hooks rely on git metadata; skip sandboxed flake checks.
        check.enable = false;

        settings = {
          excludes = [
            "^inputs/"
          ];

          default_stages = [
            "pre-commit"
            "manual"
          ];

          hooks = {
            check-json.enable = true;

            shellcheck = {
              enable = true;
              # ShellCheck cannot parse zsh.
              excludes = [ "\\.zsh$" ];
            };

            actionlint.enable = true;

            zizmor = {
              enable = true;
              # Online, so a commit that triggers it needs the network and a token.
              stages = [ "pre-commit" ];
              entry = "${config.packages.hook-zizmor}/bin/hook-zizmor";
              args = [ "--persona=pedantic" ] ++ zizmorArgs;
              files = zizmorFiles;
              pass_filenames = false;
            };

            # build.sh runs the manual sweep on every deploy, also offline. The
            # default persona keeps a new pedantic audit from blocking a deploy.
            zizmor-offline = {
              enable = true;
              name = "zizmor-offline";
              stages = [ "manual" ];
              entry = lib.getExe pkgs.zizmor;
              args = [ "--offline" ] ++ zizmorArgs;
              files = zizmorFiles;
              pass_filenames = false;
            };

            ruff.enable = true;

            pyright = {
              enable = true;
              args = [
                "--pythonpath"
                "${
                  pkgs.python3.withPackages (ps: [
                    ps.argcomplete
                    # browser-fetch converts pages with markitdown and drives Camoucat.
                    ps.markitdown
                    ps.playwright
                    ps.publicsuffixlist
                    (pkgs.callPackage ../../packages/camoucat { }).python
                    # private-fonts sets font weights with fontTools.
                    ps.fonttools
                    ps.pillow
                    # kagi-search renders PDF pages with PDFium.
                    ps.pypdfium2
                  ])
                }/bin/python3"
              ];
              files = "\\.py$";
              pass_filenames = false;
              stages = [
                "pre-push"
                "manual"
              ];
            };

            yamllint = {
              enable = true;
              # GitHub Actions workflows are checked by actionlint instead.
              excludes = [ "^\\.github/workflows/" ];
              settings.preset = "relaxed";
            };

            treefmt = {
              enable = true;
              settings.fail-on-change = true;
              settings.no-cache = true;
              require_serial = true;
            };

            deadnix.enable = true;

            # Built-in statix hook doesn't pass filenames; keep staged-only behavior.
            statix = {
              enable = true;
              pass_filenames = true;
              entry = "${config.packages.hook-statix}/bin/hook-statix";
            };

            nix-parse = {
              enable = true;
              name = "nix-parse";
              description = "Parse staged Nix files with nix-instantiate --parse.";
              entry = "${config.packages.hook-nix-parse}/bin/hook-nix-parse";
              pass_filenames = true;
              files = "\\.nix$";
            };

            docs-style = {
              enable = true;
              name = "docs-style";
              description = "Check staged Markdown against docs/technical-writing/style-guide.md.";
              entry = "${config.packages.hook-docs-style}/bin/hook-docs-style";
              pass_filenames = true;
              files = "\\.md$";
              # pre-commit only: the manual sweep passes every tracked page, not just staged ones.
              stages = [ "pre-commit" ];
              # Exempt paths are matched inside the hook, where tests/docs-style
              # pins them.
            };

            luacheck = {
              enable = true;
              entry = "${config.packages.hook-luacheck}/bin/hook-luacheck";
            };

            rumdl.enable = true;

            typos = {
              enable = true;
              settings.configPath = ".typos.toml";
            };

            pre-commit-hook-ensure-sops = {
              enable = true;
              # secrets is a mode-160000 gitlink, so the superproject index
              # never presents secrets/<file> paths and this filter matches
              # nothing today. Keep it for a future de-submoduled checkout;
              # secrets-no-cleartext is the actual gate. The pinned hook parses
              # .yaml and .json; .yml, binary, extensionless, Markdown, and
              # dotenv payloads remain with the evaluation-time gate. Exclude
              # local decryption, template, and exact Git metadata conventions.
              files = "^secrets/(?!(?:.*/)?(?:\\.git(?:/.*)?|\\.gitignore|\\.gitattributes|\\.gitmodules|\\.gitkeep)$|(?:.*/)?decrypted_[^/]*(?:/.*)?$|(?:.*/)?[^/]*\\.dec\\.[^/]*(?:/.*)?$|.*\\.example$).*\\.(yaml|json)$";
            };

            gitleaks = {
              enable = true;
              name = "gitleaks";
              description = "Scan changed files manually and outgoing commits before pushing.";
              entry = "${config.packages.hook-gitleaks}/bin/hook-gitleaks";
              args = lib.mkForce [ "--changed" ];
              pass_filenames = false;
              always_run = true;
              stages = [
                "pre-push"
                "manual"
              ];
            };

            flake-checker = {
              enable = true;
              name = "flake-checker";
              description = "Check flake.lock Nixpkgs inputs for supported upstream freshness.";
              entry = builtins.concatStringsSep " " [
                "${pkgs.flake-checker}/bin/flake-checker"
                "--no-telemetry"
                "--fail-mode"
                "--condition \"${flakeCheckerCondition}\""
              ];
              pass_filenames = false;
              files = "";
              always_run = true;
              stages = [
                "pre-push"
                "manual"
              ];
            };

            apps-catalog-sync = {
              enable = true;
              name = "apps-catalog-sync";
              description = "Ensure apps-enable.nix files match the registered app modules.";
              entry = "${config.packages.hook-apps-catalog-sync}/bin/hook-apps-catalog-sync";
              pass_filenames = false;
              always_run = true;
              stages = [
                "pre-push"
                "manual"
              ];
            };

            build-sh-completion-sync = {
              enable = true;
              name = "build-sh-completion-sync";
              description = "Ensure modules/apps/_build-sh-completion.zsh lists the same flags as build.sh.";
              entry = "${config.packages.hook-build-sh-completion-sync}/bin/hook-build-sh-completion-sync";
              pass_filenames = false;
              files = "^(build\\.sh|modules/apps/_build-sh-completion\\.zsh)$";
              stages = [
                "pre-push"
                "manual"
              ];
            };

            mcp-docs-sync = {
              enable = true;
              name = "mcp-docs-sync";
              description = "Ensure MCP reference docs match the generated agents.mcp output.";
              entry = "${config.packages.hook-mcp-docs-sync}/bin/hook-mcp-docs-sync";
              pass_filenames = false;
              files = "^(modules/agents/mcp\\.nix|modules/agents/mcp/servers\\.nix)$";
              stages = [
                "pre-push"
                "manual"
              ];
            };
          };
        };
      };
    };
}
