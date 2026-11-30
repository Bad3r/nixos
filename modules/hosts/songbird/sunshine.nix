{
  config,
  lib,
  secretsRoot,
  ...
}:
let
  secretFile = secretsRoot + "/sunshine.yaml";
  inherit (config.flake.lib.nixos.hosts.songbird) sopsRuntimeReady;
  secretReady = sopsRuntimeReady && builtins.pathExists secretFile;
in
{
  configurations.nixos.songbird.module =
    { config, metaOwner, ... }:
    let
      ready = secretReady && lib.attrByPath [ "security" "repoSecrets" "enable" ] true config;
    in
    {
      config = lib.mkMerge [
        {
          # Encode on the RTX 5080 via NVENC: DP-4 is driven by it, avoiding
          # cross-GPU copies and Intel iHD VA-API rate-control shimmer.
          services.sunshine.extended.settings = {
            capture = "x11";
            encoder = "nvenc";
          };
        }

        (lib.mkIf ready {
          sops.secrets."sunshine/trusted-clients" = {
            sopsFile = secretFile;
            key = "trusted_clients";
            owner = metaOwner.username;
            mode = "0400";
          };

          services.sunshine.extended.idleUnpair = {
            enable = true;
            trustedClientsFile = config.sops.secrets."sunshine/trusted-clients".path;
          };
        })

        (lib.mkIf (!ready) {
          warnings = [
            "songbird keeps paired Sunshine clients until manually unpaired while SOPS decryption keys are missing, security.repoSecrets.enable is false, or sunshine.yaml is absent."
          ];
        })
      ];
    };
}
