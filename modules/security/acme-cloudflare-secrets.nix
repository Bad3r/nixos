{ lib, secretsRoot, ... }:
{
  # System-scoped sops-nix declaration for the ACME DNS API token.
  #
  # Decrypts a token into /run/secrets/cf-api-token for use by
  # security.acme.certs.*.credentialFiles."CF_DNS_API_TOKEN_FILE".
  #
  # How to provide the encrypted file:
  # - Create secrets/cf-api-token.yaml with a YAML key `cf_api_token: <value>`
  #   and encrypt it using sops, following docs/sops/README.md and
  #   docs/sops/sops-dotfile.example.yaml.
  # - This module declares the secret only when the file exists, sops options
  #   are available, and security.repoSecrets.enable is true (defaulting true
  #   when the option is absent).
  flake.nixosModules.base =
    { config, options, ... }:
    let
      cfTokenFile = secretsRoot + "/cf-api-token.yaml";
      cfTokenExists = builtins.pathExists cfTokenFile;
      repoSecretsEnabled = lib.attrByPath [ "security" "repoSecrets" "enable" ] true config;
    in
    {
      # Hosts import the shared sops runtime module separately, so this module
      # only declares the secret when sops options exist and repo secrets are enabled.
      config = lib.optionalAttrs (options ? sops) (
        lib.mkIf (cfTokenExists && repoSecretsEnabled) {
          sops.secrets."cf-api-token" = {
            sopsFile = cfTokenFile;
            key = "cf_api_token"; # read the single YAML key value
            mode = "0400";
            path = "/run/secrets/cf-api-token";
          };
        }
      );
    };
}
