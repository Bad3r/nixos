{
  flake.homeManagerModules.googleDeveloperKnowledgeSecrets =
    {
      lib,
      config,
      metaOwner,
      secretsRoot,
      ...
    }:
    let
      cfg = config.home.googleDeveloperKnowledgeSecrets;
      secretFile = secretsRoot + "/google-developer-knowledge-mcp.yaml";
      secretFileExists = builtins.pathExists secretFile;
      homeDirectory = "/home/${metaOwner.username}";
      inherit (import ../agents/antigravity-cli/_google-developer-knowledge.nix) relativePath;
    in
    {
      options.home.googleDeveloperKnowledgeSecrets.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to provision the Google Developer Knowledge service-account key used as Application Default Credentials.";
      };

      config = lib.mkMerge [
        (lib.mkIf (cfg.enable && secretFileExists) {
          sops.secrets."google-developer-knowledge/service-account" = {
            sopsFile = secretFile;
            key = "service_account_json";
            path = "${homeDirectory}/.local/share/${relativePath}";
            mode = "0400";
          };
        })

        (lib.mkIf (cfg.enable && !secretFileExists) {
          warnings = [
            "home.googleDeveloperKnowledgeSecrets.enable is true but ${toString secretFile} is missing; skipping the Google Developer Knowledge service-account secret."
          ];
        })
      ];
    };
}
