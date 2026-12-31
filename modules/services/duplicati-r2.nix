{ config, secretsRoot, ... }:
let
  inherit (config.flake.lib.security) sopsInstallSecretsDeps sopsInstallSecretsService;
  module =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        concatStringsSep
        literalExpression
        mapAttrs
        mapAttrs'
        mapAttrsToList
        mkEnableOption
        mkIf
        mkOption
        mkPackageOption
        optionalAttrs
        types
        genAttrs
        ;

      cfg = config.services.duplicati-r2;

      credentialsSecretPath = secretsRoot + "/duplicati-r2.yaml";
      credentialsExist = builtins.pathExists credentialsSecretPath;

      credentialNames = [
        "AWS_ACCESS_KEY_ID"
        "AWS_SECRET_ACCESS_KEY"
        "R2_ACCOUNT_ID"
        "R2_API_TOKEN"
        "R2_BUCKET"
        "R2_S3_ENDPOINT"
        "R2_S3_ENDPOINT_URL"
        "R2_REGION"
        "DUPLICATI_PASSPHRASE"
      ];

      defaultCredentials = genAttrs credentialNames (name: {
        secret = "duplicati-r2/${name}";
      });

      credentialModule = types.submodule (
        { name, ... }:
        {
          options = {
            secret = mkOption {
              type = types.str;
              default = defaultCredentials.${name}.secret or "duplicati-r2/${name}";
              description = "SOPS selector that resolves to ${name}.";
            };
          };
        }
      );

      targetModule = types.submodule (
        { name, ... }:
        {
          options = {
            enable = mkOption {
              type = types.bool;
              default = true;
              description = ''
                Whether target ${name} is active. When false, the generator
                skips this target so no backup or verification units are
                created for it. Existing remote backups are not touched.
              '';
            };

            source = mkOption {
              type = types.path;
              description = "Absolute path that Duplicati should back up for target ${name}.";
              example = "/var/lib/data";
            };

            onCalendar = mkOption {
              type = types.str;
              description = "systemd OnCalendar expression scheduling backups for target ${name}.";
              example = "Tue,Fri 03:00:00";
            };

            stateDir = mkOption {
              type = types.nullOr types.path;
              default = null;
              description = "Optional override for the per-target SQLite directory.";
              example = "/var/lib/duplicati-r2/home";
            };

            retention = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Duplicati retention rule applied to target ${name}.";
              example = "14D:1D,12M:1M";
            };

            extraArgs = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "Additional arguments appended to duplicati-cli invocations for target ${name}.";
            };

            destSubpath = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Optional override for the destination subpath within the bucket. Defaults to the target key.";
            };
          };
        }
      );

      verifyModule = types.submodule {
        options = {
          onCalendar = mkOption {
            type = types.str;
            description = "systemd OnCalendar expression shared by verification timers.";
            example = "weekly";
          };

          samples = mkOption {
            type = types.ints.positive;
            default = 200;
            description = "Number of random samples duplicati-cli test should request.";
          };
        };
      };

      manifestDest = "/run/duplicati-r2/config.json";
      manifestTemplateName = "duplicati-r2-manifest.json";
      generatorServiceName = "duplicati-r2-generate-units";
      # Gate the dependency on `sops.useSystemdActivation`: sops-nix only
      # creates `sops-install-secrets.service` under that mode (issue #37);
      # activation-script hosts decrypt secrets before any unit ordering.
      installSecretsDeps = sopsInstallSecretsDeps config;
      generatedUnitAfter = concatStringsSep " " ([ "network-online.target" ] ++ installSecretsDeps);
      generatedUnitRequiresLine = lib.optionalString (
        installSecretsDeps != [ ]
      ) "\nRequires=${sopsInstallSecretsService}";

      usingSecret = cfg.configFile != null;

      defaultStateDir = toString cfg.stateDir;
      defaultBucket = cfg.bucket;
      defaultEnvFile = toString cfg.environmentFile;
      effectiveHostname =
        if cfg.hostname != null && cfg.hostname != "" then
          cfg.hostname
        else
          config.networking.hostName or null;

      inlineManifest =
        if usingSecret then
          null
        else
          {
            environmentFile = defaultEnvFile;
            bucket = defaultBucket;
            stateDir = defaultStateDir;
          }
          // optionalAttrs (effectiveHostname != null) { hostname = effectiveHostname; }
          // {
            targets = mapAttrs (name: target: {
              path = toString target.source;
              inherit (target)
                enable
                onCalendar
                retention
                extraArgs
                destSubpath
                ;
              stateDir =
                if target.stateDir != null then toString target.stateDir else "${defaultStateDir}/${name}";
            }) cfg.targets;
          }
          // optionalAttrs (cfg.verify != null) {
            verify = {
              inherit (cfg.verify) onCalendar samples;
            };
          };

      manifestSource =
        if usingSecret then
          manifestDest
        else
          pkgs.writeText "duplicati-r2-manifest.json" (builtins.toJSON inlineManifest);

      targetInputs = [
        pkgs.acl
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.hostname
        pkgs.jq
        pkgs.util-linux
      ];

      backupScript = pkgs.writeShellApplication {
        name = "duplicati-r2-backup";
        runtimeInputs = targetInputs;
        text = ''
          duplicati_cli=${cfg.package}/bin/duplicati-cli

        ''
        + builtins.readFile ./_duplicati-r2-target-setup.sh
        + builtins.readFile ./_duplicati-r2-backup.sh;
      };

      verifyScript = pkgs.writeShellApplication {
        name = "duplicati-r2-verify";
        runtimeInputs = targetInputs;
        text = ''
          duplicati_cli=${cfg.package}/bin/duplicati-cli

        ''
        + builtins.readFile ./_duplicati-r2-target-setup.sh
        + builtins.readFile ./_duplicati-r2-verify.sh;
      };

      generatorScript = pkgs.writeShellApplication {
        name = "duplicati-r2-generate-units";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
          pkgs.systemd
        ];
        text = ''
          unit_after=${lib.escapeShellArg generatedUnitAfter}
          unit_requires_line=${lib.escapeShellArg generatedUnitRequiresLine}

        ''
        + builtins.readFile ./_duplicati-r2-generate-units.sh;
      };
    in
    {
      options.services.duplicati-r2 = {
        enable = mkEnableOption "Duplicati R2 backup services";

        package = mkPackageOption pkgs "duplicati" { };

        # Set on every host so tests reach the scripts without the secrets that enable the service.
        generatorPackage = mkOption {
          type = types.package;
          internal = true;
          readOnly = true;
          default = generatorScript;
          description = "Script that renders the backup and verify units from the manifest.";
        };

        backupPackage = mkOption {
          type = types.package;
          internal = true;
          readOnly = true;
          default = backupScript;
          description = "Script the generated backup units run for each target.";
        };

        verifyPackage = mkOption {
          type = types.package;
          internal = true;
          readOnly = true;
          default = verifyScript;
          description = "Script the generated verify units run for each target.";
        };

        configFile = mkOption {
          type = types.nullOr types.path;
          default = null;
          description = ''
            Path to a SOPS-encrypted JSON manifest describing backup targets.
            When set, the file is decrypted via sops.templates during activation
            so the plaintext never enters the Nix store.
          '';
          example = literalExpression "secretsRoot + \"/duplicati-config.json\"";
        };

        environmentFile = mkOption {
          type = types.path;
          default = "/etc/duplicati/r2.env";
          description = "Location of the rendered environment file containing R2 credentials.";
        };

        stateDir = mkOption {
          type = types.path;
          default = "/var/lib/duplicati-r2";
          description = "Root directory for Duplicati state (per-target SQLite databases).";
        };

        stateDirReadableBy = mkOption {
          type = types.listOf types.str;
          default = [ ];
          example = literalExpression "[ metaOwner.username ]";
          description = ''
            Usernames granted read-only POSIX ACL access to the state
            directory and the SQLite databases inside (including those
            nested under per-target subdirectories). Existing files are
            covered via depth-aware glob rules; new files inherit access
            through default ACLs on the state directory and on each
            per-target subdirectory. The base mode stays 0700 root:root.

            Each of these users also gets a copy of
            `services.duplicati-r2.environmentFile`, owned by them with mode
            0400, so `duplicati-r2-extract` can read the R2 credentials and
            the passphrase without sudo.
          '';
        };

        bucket = mkOption {
          type = types.str;
          default = "duplicati-nixos-backups";
          description = "Cloudflare R2 bucket name used for backups.";
        };

        hostname = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = ''
            Optional hostname override for destination layout. Defaults to the
            system's networking.hostName when unset.
          '';
        };

        credentials = mkOption {
          type = types.attrsOf credentialModule;
          default = defaultCredentials;
          description = ''
            Mapping from environment variable names to SOPS selectors resolving
            to credential values in <filename>secrets/duplicati-r2.yaml</filename>.
          '';
          example = literalExpression ''
            let
              prefix = "my-r2/";
            in {
              AWS_ACCESS_KEY_ID.secret = prefix + ("aws" + "AccessKeyId");
              AWS_SECRET_ACCESS_KEY.secret = prefix + ("awsSecret" + "AccessKey");
            }
          '';
        };

        targets = mkOption {
          type = types.attrsOf targetModule;
          default = { };
          description = "Declarative backup targets rendered into the runtime manifest when no external configFile is supplied.";
        };

        verify = mkOption {
          type = types.nullOr verifyModule;
          default = null;
          description = "Optional verification schedule applied per target.";
        };
      };

      config = mkIf cfg.enable (
        let
          secretsDeclared = mapAttrs' (
            envName: value:
            let
              selector = value.secret;
            in
            lib.nameValuePair "duplicati-r2/${envName}" {
              sopsFile = credentialsSecretPath;
              format = "yaml";
              key = selector;
              mode = "0400";
              owner = "root";
            }
          ) cfg.credentials;
          envTemplate = {
            mode = "0400";
            content =
              concatStringsSep "\n" (
                mapAttrsToList (
                  envName: _: "${envName}=${config.sops.placeholder."duplicati-r2/${envName}"}"
                ) cfg.credentials
              )
              + "\n";
          };
        in
        {
          assertions = [
            {
              assertion = credentialsExist;
              message = "services.duplicati-r2 requires an encrypted credentials file at ${toString credentialsSecretPath}.";
            }
            {
              assertion = builtins.substring 0 1 (toString cfg.environmentFile) == "/";
              message = "services.duplicati-r2.environmentFile must be an absolute path.";
            }
            {
              assertion = builtins.substring 0 1 (toString cfg.stateDir) == "/";
              message = "services.duplicati-r2.stateDir must be an absolute path.";
            }
            {
              assertion = usingSecret || cfg.targets != { };
              message = "services.duplicati-r2.targets must define at least one entry when no configFile is supplied.";
            }
            {
              assertion =
                (!usingSecret)
                || (cfg.configFile != null && builtins.substring 0 1 (toString cfg.configFile) == "/");
              message = "services.duplicati-r2.configFile must be an absolute path when provided.";
            }
            {
              assertion = (!usingSecret) || builtins.pathExists cfg.configFile;
              message = "services.duplicati-r2.configFile points to a missing encrypted manifest.";
            }
          ];

          environment.systemPackages = [ cfg.package ];

          # Read-only path/snapshot CLI for maintainers granted the state-dir
          # ACL. Implements Cut A of
          # docs/drafts/duplicati-r2-readonly-mount-investigation.md.
          programs.duplicati-r2-tools.extended.enable = mkIf (cfg.stateDirReadableBy != [ ]) (
            lib.mkOverride 1050 true
          );

          sops.secrets = lib.mkMerge [
            secretsDeclared
            (mkIf usingSecret {
              "duplicati-r2/manifest" = {
                sopsFile = cfg.configFile;
                format = "binary";
                mode = "0400";
                owner = "root";
              };
            })
          ];

          sops.templates = lib.mkMerge [
            {
              "duplicati-r2-env" = envTemplate // {
                path = cfg.environmentFile;
                owner = "root";
                group = "root";
                restartUnits = [ "${generatorServiceName}.service" ];
              };
            }
            # sops-nix puts a symlink at environmentFile and renders the content
            # anew on each activation, so an ACL there gives a user no access.
            # duplicati-r2-extract looks for these copies by name.
            (lib.listToAttrs (
              map (
                user: lib.nameValuePair "duplicati-r2-env-${user}" (envTemplate // { owner = user; })
              ) cfg.stateDirReadableBy
            ))
            (mkIf usingSecret {
              ${manifestTemplateName} = {
                path = manifestDest;
                mode = "0400";
                owner = "root";
                group = "root";
                restartUnits = [ "${generatorServiceName}.service" ];
                content = config.sops.placeholder."duplicati-r2/manifest";
              };
            })
          ];

          systemd.services.${generatorServiceName} = {
            description = "Generate Duplicati R2 systemd units";
            after = installSecretsDeps ++ [ "network-online.target" ];
            requires = installSecretsDeps;
            wants = [ "network-online.target" ];
            wantedBy = [ "multi-user.target" ];
            restartTriggers = [
              manifestSource
              backupScript
              verifyScript
            ];
            startLimitBurst = 3;
            startLimitIntervalSec = 3600;
            environment = {
              DUPLICATI_R2_CONFIG_SOURCE = manifestSource;
              DUPLICATI_R2_CONFIG_DEST = manifestDest;
              DUPLICATI_R2_BACKUP_EXEC = "${cfg.backupPackage}/bin/duplicati-r2-backup";
              DUPLICATI_R2_VERIFY_EXEC = "${cfg.verifyPackage}/bin/duplicati-r2-verify";
              DUPLICATI_R2_DEFAULT_BUCKET = defaultBucket;
              DUPLICATI_R2_DEFAULT_STATE_DIR = defaultStateDir;
              DUPLICATI_R2_DEFAULT_ENV_FILE = defaultEnvFile;
              DUPLICATI_R2_VERIFY_SAMPLES_DEFAULT =
                if cfg.verify != null then builtins.toString cfg.verify.samples else "200";
            };
            serviceConfig = {
              Type = "oneshot";
              ExecStart = "${cfg.generatorPackage}/bin/duplicati-r2-generate-units";
              Restart = "on-failure";
              RestartSec = "30s";
            };
          };

          systemd.tmpfiles.rules = [
            ''d "${cfg.stateDir}" 0700 root root - -''
          ]
          ++ lib.concatMap (user: [
            # Each named-user grant must be paired with an explicit mask, otherwise
            # the kernel computes mask::--- from the empty group bits on a 0700
            # directory and the named user's effective permissions collapse to ---.
            # The default-ACL entries propagate u:<user>:rX to descendants, but
            # POSIX-ACL inheritance filters the new file's mask through its
            # create-mode group bits, so files duplicati creates with mode 0600
            # land with mask::--- and the named-user grant is again filtered out.
            # The third A+ rule fixes pre-existing files at activation; the
            # backup script (above) reapplies m::r-x post-run to cover SQLite
            # files duplicati creates between activations.
            ''A+ "${cfg.stateDir}" - - - - u:${user}:rX,m::r-x,d:u:${user}:rX,d:m::r-x''
            ''A+ "${cfg.stateDir}"/* - - - - u:${user}:rX,m::r-x,d:u:${user}:rX,d:m::r-x''
            ''A+ "${cfg.stateDir}"/*/* - - - - u:${user}:rX,m::r-x''
          ]) cfg.stateDirReadableBy;
        }
      );
    };
in
{
  # flake-parts types nixosModules as attrsOf deferredModule, so a nested
  # `services.duplicati-r2` key would collapse into an unimportable module.
  # Only the flat alias is sound; hosts import it via hosts/common/imports.nix.
  flake.nixosModules."duplicati-r2" = module;
}
