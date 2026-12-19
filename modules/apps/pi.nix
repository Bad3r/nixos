/*
  Package: pi
  Description: Minimal terminal coding agent.
  Homepage: https://pi.dev
  Documentation: https://github.com/earendil-works/pi/tree/main/packages/coding-agent/docs
  Repository: https://github.com/earendil-works/pi

  Summary:
    * Sends four tools and a short system prompt, which suits local models with small context windows.
    * Reads AGENTS.md and CLAUDE.md, and compacts long sessions.

  Options:
    -p, --print: Run one prompt non-interactively.
    -c, --continue: Continue the last session.
    --model <provider/model>: Select the model.

  Notes:
    * Runs every shell command and file edit without asking.
    * Uses the local LiteRT-LM server when programs.litert-lm.extended is enabled.
*/
{ inputs, ... }:
{
  flake.nixosModules.apps.pi =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.pi.extended;
    in
    {
      options.programs.pi.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable pi.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.pi;
          defaultText = lib.literalExpression "inputs.llm-agents.packages.\${system}.pi";
          description = "The pi package to use.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };

  flake.homeManagerModules.apps.pi =
    {
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      enabled = lib.attrByPath [ "programs" "pi" "extended" "enable" ] false osConfig;
      server = lib.attrByPath [ "programs" "litert-lm" "extended" ] { enable = false; } osConfig;
      defaultSettings = (pkgs.formats.json { }).generate "pi-settings.json" {
        defaultProvider = "litert";
        defaultModel = server.model.name;
      };
    in
    {
      config = lib.mkIf (enabled && server.enable) {
        home.file.".pi/agent/models.json".source = (pkgs.formats.json { }).generate "pi-models.json" {
          providers.litert = {
            baseUrl = "http://127.0.0.1:${toString server.port}/v1";
            api = "openai-completions";
            # The server checks no key, but pi hides a provider without one.
            apiKey = "local";
            models = [
              {
                id = server.model.name;
                name = "${server.model.name} (LiteRT-LM)";
                contextWindow = server.model.contextSize;
                maxTokens = 8192;
                input = [
                  "text"
                  "image"
                ];
              }
            ];
          };
        };

        # Without a default, pi prefers a hosted provider whose API key is in the environment.
        # pi rewrites this file, so it is only created, never replaced.
        home.activation.piDefaultModel = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if [ ! -e "$HOME/.pi/agent/settings.json" ]; then
            run install -D -m 0644 ${defaultSettings} "$HOME/.pi/agent/settings.json"
          fi
        '';
      };
    };
}
