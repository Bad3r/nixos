/*
  Package: rclone
  Description: Command-line cloud storage sync utility supporting many providers.
  Homepage: https://rclone.org/
*/

_: {
  flake.homeManagerModules.apps.rclone =
    {
      config,
      osConfig,
      lib,
      pkgs,
      secretsRoot,
      ...
    }:
    let
      nixosEnabled = lib.attrByPath [ "programs" "rclone" "extended" "enable" ] false osConfig;
      gdriveSecretFile = secretsRoot + "/rclone_gdrive.env";
      gdriveSecretExists = builtins.pathExists gdriveSecretFile;
      gdriveEnvPath = lib.attrByPath [ "sops" "secrets" "rclone/gdrive-env" "path" ] null osConfig;
      repoSecretsEnabled = osConfig.security.repoSecrets.enable;
      gdriveSecretContents = if gdriveSecretExists then builtins.readFile gdriveSecretFile else "";
      gdriveTokenExists = lib.hasInfix "GDRIVE_TOKEN=" gdriveSecretContents;
      gdriveReady = gdriveSecretExists && repoSecretsEnabled && gdriveEnvPath != null;
      protondriveSecretFile = secretsRoot + "/rclone_protondrive.env";
      protondriveSecretExists = builtins.pathExists protondriveSecretFile;
      protondriveEnvPath = lib.attrByPath [
        "sops"
        "secrets"
        "rclone/protondrive-env"
        "path"
      ] null osConfig;
      protondriveAuth =
        lib.attrByPath
          [
            "programs"
            "rclone"
            "extended"
            "protonDrive"
          ]
          {
            enable = false;
            authSource = "sops";
            onePassword = {
              usernameRef = "";
              passwordRef = "";
              otpRef = "";
              mailboxPasswordRef = "";
            };
          }
          osConfig;
      protondriveOnePassword = protondriveAuth.onePassword or { };
      # otp_secret_key and mailbox_password are per-account optional (2FA /
      # two-password accounts only), so an empty ref opts out instead of
      # failing readiness; a non-empty ref still must be an op:// reference.
      protondriveOptionalRefValid = ref: ref == "" || lib.hasPrefix "op://" ref;
      protondriveOnePasswordReady =
        protondriveAuth.enable
        && protondriveAuth.authSource == "onePassword"
        && lib.hasPrefix "op://" (protondriveOnePassword.usernameRef or "")
        && lib.hasPrefix "op://" (protondriveOnePassword.passwordRef or "")
        && protondriveOptionalRefValid (protondriveOnePassword.otpRef or "")
        && protondriveOptionalRefValid (protondriveOnePassword.mailboxPasswordRef or "");
      protondriveSopsSelected = protondriveAuth.enable && protondriveAuth.authSource == "sops";
      protondriveSopsReady =
        protondriveSopsSelected
        && protondriveSecretExists
        && repoSecretsEnabled
        && protondriveEnvPath != null;
      protondriveReady = protondriveSopsReady || protondriveOnePasswordReady;
      r2SecretFile = secretsRoot + "/r2.yaml";
      r2SecretExists = builtins.pathExists r2SecretFile;
      r2SecretsEnabled = lib.attrByPath [ "home" "r2Secrets" "enable" ] false config;
      r2EndpointAvailable = r2SecretsEnabled && r2SecretExists;
      renderedRcloneConfig = "${config.xdg.configHome}/rclone/rclone.conf";
      rclonePackage = lib.attrByPath [ "programs" "rclone" "extended" "package" ] pkgs.rclone osConfig;
      rcloneExecutable = lib.getExe' rclonePackage "rclone";
      # The 1Password desktop app authorizes CLI integration by the caller's
      # effective onepassword-cli group, which only the setgid wrapper from
      # programs._1password carries; the plain package binary runs without it
      # and every op read fails. modules/apps/rclone/nixos.nix asserts the wrapper
      # exists whenever the op:// source is selected, so falling back to the
      # package would only substitute one failing binary for another while
      # making the unfree CLI a store reference of the activation script, which
      # is emitted for every host with programs.rclone.extended.enable.
      onePasswordWrapperDir = lib.attrByPath [ "security" "wrapperDir" ] "/run/wrappers/bin" osConfig;
      onePasswordExecutable = "${onePasswordWrapperDir}/op";
      # Ownership guard inputs. The r2-flake Home Manager module declares
      # programs.r2-cloud only when a host policy imports it, so probe with
      # attrByPath instead of reading undeclared options.
      r2CloudCfg = lib.attrByPath [ "programs" "r2-cloud" ] { } config;
      r2CloudRcloneConfigPath =
        if r2CloudCfg ? rcloneConfigPath then toString r2CloudCfg.rcloneConfigPath else "";
      r2CloudClaimsRenderedConfig =
        (r2CloudCfg.enable or false)
        && (r2CloudCfg.enableRcloneRemote or false)
        && r2CloudRcloneConfigPath == renderedRcloneConfig;
    in
    {
      config = lib.mkIf nixosEnabled (
        lib.mkMerge [
          {
            # This module is the single writer of renderedRcloneConfig while
            # programs.rclone.extended.enable is set; other generators must
            # target a different path (see docs/apps/r2-cloud/home-manager-r2-cloud.md).
            assertions = [
              {
                assertion = !r2CloudClaimsRenderedConfig;
                message = "programs.rclone.extended.enable makes modules/apps/rclone/home.nix the owner of ${renderedRcloneConfig}, but programs.r2-cloud.enableRcloneRemote also renders programs.r2-cloud.rcloneConfigPath = ${r2CloudRcloneConfigPath}. Set programs.r2-cloud.enableRcloneRemote = false (as modules/lib/r2-runtime.nix does) or point programs.r2-cloud.rcloneConfigPath at a different file.";
              }
              {
                assertion = config.programs.rclone.remotes == { };
                message = "programs.rclone.remotes would make the upstream Home Manager rclone-config generator a second writer of ${renderedRcloneConfig} next to the activation writer in modules/apps/rclone/home.nix. Keep remotes empty or retire the activation writer first.";
              }
            ];

            programs.rclone = {
              enable = true;
              package = rclonePackage;
            };

            home.activation.configureRcloneConfig = lib.hm.dag.entryAfter [ "reloadSystemd" ] (
              ''
                renderedConfig=${lib.escapeShellArg renderedRcloneConfig}
                endpointFile=${
                  lib.escapeShellArg (
                    if r2EndpointAvailable then config.sops.templates."rclone/r2-endpoint".path else ""
                  )
                }
                gdriveEnabled=${lib.boolToString gdriveReady}
                gdriveEnvPath=${lib.escapeShellArg (if gdriveReady then gdriveEnvPath else "")}
                protondriveEnabled=${lib.boolToString protondriveReady}
                protondriveEnvPath=${lib.escapeShellArg (if protondriveSopsReady then protondriveEnvPath else "")}
                protondriveAuthSource=${lib.escapeShellArg protondriveAuth.authSource}
                protondriveUsernameRef=${lib.escapeShellArg (protondriveOnePassword.usernameRef or "")}
                protondrivePasswordRef=${lib.escapeShellArg (protondriveOnePassword.passwordRef or "")}
                protondriveOtpRef=${lib.escapeShellArg (protondriveOnePassword.otpRef or "")}
                protondriveMailboxPasswordRef=${
                  lib.escapeShellArg (protondriveOnePassword.mailboxPasswordRef or "")
                }
                opExecutable=${lib.escapeShellArg onePasswordExecutable}
                rcloneExecutable=${lib.escapeShellArg rcloneExecutable}

              ''
              + builtins.readFile ./_configure-rclone.sh
            );
          }

          (lib.mkIf r2EndpointAvailable {
            sops.templates."rclone/r2-endpoint" = {
              content = ''
                https://${config.sops.placeholder."cloudflare/r2/account-id"}.r2.cloudflarestorage.com
              '';
              mode = "0400";
            };
          })

          (lib.mkIf (gdriveSecretExists && (!repoSecretsEnabled)) {
            warnings = [
              "programs.rclone.extended.enable is true and ${toString gdriveSecretFile} exists, but security.repoSecrets.enable is false on this host; skipping gdrive remote setup. Activation rewrites ~/.config/rclone/rclone.conf, so put the remote in a separate file and use it with `rclone --config <file>`, or enable repo secrets after SOPS decryption is configured."
            ];
          })

          (lib.mkIf (gdriveSecretExists && repoSecretsEnabled && gdriveEnvPath == null) {
            warnings = [
              "programs.rclone.extended.enable is true and ${toString gdriveSecretFile} exists, but no system-side rclone/gdrive-env secret path was declared in osConfig; skipping gdrive remote setup."
            ];
          })

          (lib.mkIf (gdriveSecretExists && !gdriveTokenExists) {
            warnings = [
              "rclone gdrive credentials were loaded from ${toString gdriveSecretFile}, but no GDRIVE_TOKEN was found. Obtain a Drive token with a temporary rclone config or `rclone authorize drive <client_id> <client_secret>`, then store the resulting JSON, wrapped in single quotes, as GDRIVE_TOKEN in ${toString gdriveSecretFile}."
            ];
          })

          # Only the SOPS source needs the secret; under the 1Password source the
          # system side declares no rclone/protondrive-env path, so an ungated
          # warning fires while the remote renders fine.
          (lib.mkIf (protondriveSopsSelected && protondriveSecretExists && (!repoSecretsEnabled)) {
            warnings = [
              "programs.rclone.extended.protonDrive.authSource is \"sops\" and ${toString protondriveSecretFile} exists, but security.repoSecrets.enable is false on this host; skipping protondrive remote setup. Activation rewrites ~/.config/rclone/rclone.conf, so put the remote in a separate file and use it with `rclone --config <file>`, or enable repo secrets after SOPS decryption is configured."
            ];
          })

          (lib.mkIf
            (
              protondriveSopsSelected
              && protondriveSecretExists
              && repoSecretsEnabled
              && protondriveEnvPath == null
            )
            {
              warnings = [
                "programs.rclone.extended.protonDrive.authSource is \"sops\" and ${toString protondriveSecretFile} exists, but no system-side rclone/protondrive-env secret path was declared in osConfig; skipping protondrive remote setup."
              ];
            }
          )
        ]
      );
    };
}
