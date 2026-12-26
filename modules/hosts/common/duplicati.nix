# Shared duplicati-r2 wiring. Activates only when the duplicati-r2 module is
# exported, both encrypted payloads exist, the host registry sets
# sopsRuntimeReady, and security.repoSecrets.enable is true. Hosts opt their owner into read access on the state
# directory with flake.lib.nixos.hosts.<host>.duplicatiStateDirReadable.
{
  config,
  lib,
  metaOwner,
  secretsRoot,
  ...
}:
let
  manifestFile = secretsRoot + "/duplicati-config.json";
  credentialsFile = secretsRoot + "/duplicati-r2.yaml";
  duplicatiModuleExists = lib.hasAttrByPath [ "flake" "nixosModules" "duplicati-r2" ] config;
  duplicatiSecretsExist = (builtins.pathExists manifestFile) && (builtins.pathExists credentialsFile);
  hostsRegistry = config.flake.lib.nixos.hosts or { };

  body =
    {
      config,
      hostName,
      lib,
      ...
    }:
    let
      hostFlags = hostsRegistry.${hostName} or { };
      sopsRuntimeReady = hostFlags.sopsRuntimeReady or false;
      duplicatiReady = duplicatiModuleExists && duplicatiSecretsExist && sopsRuntimeReady;
      duplicatiSecretsMissing = duplicatiModuleExists && sopsRuntimeReady && !duplicatiSecretsExist;
    in
    {
      # services.duplicati-r2 options exist only when the duplicati-r2 module
      # is imported; optionalAttrs keeps the undeclared path untouched.
      config =
        (lib.optionalAttrs duplicatiReady {
          services.duplicati-r2 = lib.mkIf config.security.repoSecrets.enable {
            enable = true; # Secrets are handled via sops-nix
            configFile = manifestFile;
            stateDirReadableBy = lib.optionals (hostFlags.duplicatiStateDirReadable or false) [
              metaOwner.username
            ];
          };
          warnings =
            lib.optional (!config.security.repoSecrets.enable)
              "services.duplicati-r2 is disabled on ${hostName}: security.repoSecrets.enable is false, so no backups run (timers from before a switch stay until a reboot).";
        })
        // (lib.optionalAttrs duplicatiSecretsMissing {
          warnings = [
            "services.duplicati-r2 is disabled on ${hostName}: encrypted files ${toString manifestFile} and/or ${toString credentialsFile} are missing. Initialize secrets with `git submodule update --init --recursive` or see docs/sops/README.md."
          ];
        });
    };
in
{
  flake.nixosModules.hosts-common.imports = [ body ];
}
