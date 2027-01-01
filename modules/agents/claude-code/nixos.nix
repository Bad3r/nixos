/*
  Package: claude-code
  Description: Anthropic's Claude Code CLI for agentic coding in the terminal.
  Homepage: https://docs.anthropic.com/en/docs/claude-code/overview
  Documentation: https://docs.anthropic.com/en/docs/claude-code/overview
  Repository: https://github.com/anthropics/claude-code

  Summary:
    * Provides a terminal client that connects to Claude for iterative coding, planning, and troubleshooting sessions.
    * Supports worktree context ingestion so Claude can read, diff, and suggest updates within git repositories.

  Options:
    -p, --print: Non-interactive output mode for scripting.
    --add-dir: Additional directories to allow tool access to.
    --allowedTools: Comma-separated list of tool names to allow.
    --model: Override the default model for the session.

  Notes:
    * Package sourced from llm-agents.nix flake (github:numtide/llm-agents.nix).
    * Configuration managed by Home Manager module (modules/agents/claude-code/home.nix).
*/
{ inputs, ... }:
{
  flake.nixosModules.apps.claude-code =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.claude-code.extended;

      basePackage = import ./_patched.nix {
        inherit pkgs;
        inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}) claude-code;
      };

      # Baked into the binary so a bare claude that bypasses ~/.local/bin/claude
      # still gets every _env.nix var.
      claudeSettings = import ./_settings.nix;
      nixWrapFlags = import ./_wrap-flags.nix { inherit lib; };

      wrappedPackage = basePackage.overrideAttrs (old: {
        postFixup = (old.postFixup or "") + ''
          # The pinned llm-agents package wraps bin/claude before this hook, exporting
          # DISABLE_AUTOUPDATER and DISABLE_INSTALLATION_CHECKS and defaulting
          # DISABLE_NON_ESSENTIAL_MODEL_CALLS to 1, a name 2.1.281 never reads. Each
          # inner assignment of a name listed here is deleted so the flags below alone
          # decide it, and a leftover one fails the build.
          if [ "$(head -c 2 "$out/bin/claude")" != '#!' ]; then
            echo "claude-code: expected a textual inner wrapper at bin/claude; the pinned llm-agents wrapper shape changed" >&2
            exit 1
          fi
          for name in ${lib.escapeShellArgs nixWrapFlags.strippedNames}; do
            sed -i "/^export $name=/d" "$out/bin/claude"
          done
          for name in ${lib.escapeShellArgs nixWrapFlags.strippedNames}; do
            if grep -qF "$name=" "$out/bin/claude"; then
              echo "claude-code: inner wrapper still assigns $name after strip; the pinned llm-agents wrapper shape changed" >&2
              exit 1
            fi
          done
          wrapProgram $out/bin/claude \
            ${nixWrapFlags.setFlags}
        '';
      });
    in
    {
      imports = [ (import ../_plugin-options.nix "claude-code") ];

      options.programs.claude-code.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Whether this host uses claude-code. Configures Home Manager side
            (settings, skills, MCP merge) regardless of whether any install
            method is enabled, so the binary may be managed outside Nix.
          '';
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = wrappedPackage;
          defaultText = lib.literalExpression "inputs.llm-agents.packages.\${system}.claude-code";
          description = "Claude Code package used when installMethods.nix.enable is true.";
        };

        externalBinary = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Absolute runtime path used by the Home Manager `~/.local/bin/claude`
            wrapper when both `installMethods.nix.enable` and
            `installMethods.bun.enable` are false. When null, the wrapper
            delegates to the Home Manager bun global path under XDG data home,
            so `programs.bun.extended.enable` must be true.
          '';
        };

        requestFilter = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              Whether to send Claude Code's traffic through a local mitmproxy that stops
              device check, feature flag, usage event and metrics requests. The filter sees its Anthropic traffic decrypted.
            '';
          };

          port = lib.mkOption {
            type = lib.types.port;
            default = 18094;
            description = "Loopback port of the local filter.";
          };
        };

        installMethods = {
          nix.enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              Install claude-code via Nix (adds `cfg.package` to
              `environment.systemPackages`). Default install method.
            '';
          };

          bun.enable = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = ''
              Install claude-code via `bun install -g @anthropic-ai/claude-code`
              on every Home Manager activation when the npm registry probe
              succeeds (curl against the latest-version endpoint with
              `--fail --max-time 5`). If the probe fails for any reason
              (DNS, TLS, HTTP 4xx/5xx, timeout), the install step is
              skipped, a warning is logged, and the existing binary (if any)
              at `$XDG_DATA_HOME/bun/bin/claude` is preserved. Requires
              `programs.bun.extended.enable = true`; this module automatically
              imports the `bun` Home Manager app module when the bun install
              method is enabled.
            '';
          };
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = lib.optional cfg.installMethods.nix.enable cfg.package;

        # Teammates in tmux mode run in tmux panes.
        programs.tmux.extended.enable = lib.mkIf ((claudeSettings.teammateMode or null) == "tmux") (
          lib.mkOverride 1050 true
        );

        assertions =
          let
            delegatesToBunGlobal =
              (!cfg.installMethods.nix.enable) && (!cfg.installMethods.bun.enable) && cfg.externalBinary == null;
          in
          [
            {
              assertion = cfg.externalBinary == null || lib.hasPrefix "/" cfg.externalBinary;
              message = ''
                programs.claude-code.extended.externalBinary must be an absolute path.
                The Home Manager wrapper and tweakcc shell-wrapper resolver require
                a leading "/" for the selected target.
              '';
            }
            {
              assertion = (!cfg.installMethods.bun.enable) || config.programs.bun.extended.enable;
              message = ''
                programs.claude-code.extended.installMethods.bun.enable requires
                programs.bun.extended.enable = true. Enable bun via the shared
                baseline (modules/hosts/common/apps-enable.nix) or your host's
                apps-enable.nix override before enabling the bun install method
                for claude-code.
              '';
            }
            {
              assertion = (!delegatesToBunGlobal) || config.programs.bun.extended.enable;
              message = ''
                programs.claude-code.extended.externalBinary = null with both
                claude-code install methods disabled delegates to the Home Manager
                bun global path. Enable programs.bun.extended.enable, set
                programs.claude-code.extended.externalBinary to an absolute path,
                or enable one of the claude-code install methods.
              '';
            }
          ];
      };
    };
}
