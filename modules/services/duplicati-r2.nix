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

      # Resolves the target, credentials, destination and database that the
      # backup and verify scripts share.
      targetSetup = /* bash */ ''
        set -euo pipefail

        config_path="''${DUPLICATI_R2_CONFIG:?DUPLICATI_R2_CONFIG not set}"
        slug="''${DUPLICATI_R2_TARGET:?DUPLICATI_R2_TARGET not set}"

        if [ ! -s "$config_path" ]; then
          echo "Duplicati R2: config $config_path not found or empty" >&2
          exit 1
        fi

        target_json=$(jq --arg slug "$slug" -c '.targets[$slug] // empty' "$config_path")
        if [ -z "$target_json" ] || [ "$target_json" = "null" ]; then
          echo "Duplicati R2: unknown target $slug" >&2
          exit 1
        fi

        dest_subpath=$(jq -r '.destSubpath // empty' <<<"$target_json")
        if [ -z "$dest_subpath" ]; then
          dest_subpath="$slug"
        fi

        mapfile -d "" -t extra_args < <(jq --raw-output0 '
          .extraArgs
          | if . == null then empty
            elif type == "array" and all(.[]; type == "string") then .[] | select(. != "")
            else error("expected an array of strings") end
        ' <<<"$target_json")
        # mapfile succeeds on the partial list of a jq that failed.
        if ! wait "$!"; then
          echo "Duplicati R2: invalid extraArgs for target $slug: expected an array of strings without NUL" >&2
          exit 1
        fi

        state_dir=$(jq -r '.stateDir // empty' <<<"$target_json")
        if [ -z "$state_dir" ]; then
          state_dir=$(jq -r '.stateDir // empty' "$config_path")
        fi
        if [ -z "$state_dir" ] || [ "$state_dir" = "null" ]; then
          state_dir="''${DUPLICATI_R2_DEFAULT_STATE_DIR:-/var/lib/duplicati-r2}"
        fi

        env_file=$(jq -r '.environmentFile // empty' "$config_path")
        if [ -z "$env_file" ] || [ "$env_file" = "null" ]; then
          env_file="''${DUPLICATI_R2_DEFAULT_ENV_FILE:-/etc/duplicati/r2.env}"
        fi
        if [ ! -f "$env_file" ]; then
          echo "Duplicati R2: missing environment file $env_file" >&2
          exit 1
        fi

        bucket=$(jq -r '.bucket // empty' "$config_path")
        if [ -z "$bucket" ] || [ "$bucket" = "null" ]; then
          bucket="''${DUPLICATI_R2_DEFAULT_BUCKET:-duplicati-nixos-backups}"
        fi

        manifest_hostname=$(jq -r '.hostname // empty' "$config_path")
        if [ -n "$manifest_hostname" ] && [ "$manifest_hostname" != "null" ]; then
          hostname="$manifest_hostname"
        elif [ -n "''${DEFAULT_HOSTNAME:-}" ]; then
          hostname="''${DEFAULT_HOSTNAME}"
        else
          hostname=$(hostname --short 2>/dev/null || hostname 2>/dev/null || echo duplicati)
        fi

        mkdir -p "$state_dir"

        db_slug=$(jq -nr --arg s "$slug" '$s | gsub("[^A-Za-z0-9_\\-]"; "-")')
        db_path="$state_dir/duplicati-r2-$db_slug.sqlite"

        # Backup, verification, scripts/duplicati-r2-repair.sh and
        # scripts/duplicati/duplicati-r2-restore.sh use the same database. The
        # directory is root-only, because anyone who can open a lock can hold it.
        lock_dir="''${DUPLICATI_R2_LOCK_DIR:-/run/duplicati-r2/locks}"
        install -d -m 0700 "$lock_dir"
        exec 9>>"$lock_dir/$db_slug.lock"
        if ! flock --nonblock 9; then
          echo "Duplicati R2: waiting for another operation on target $slug" >&2
          flock 9
        fi

        _duplicati_trim_ws() {
          local LC_ALL=C
          local raw=$1
          raw="''${raw#"''${raw%%[^ $'\t']*}"}"
          raw="''${raw%"''${raw##*[^ $'\t']}"}"
          printf '%s' "$raw"
        }

        # sops.templates renders raw KEY=value lines without shell quoting, so
        # sourcing the file would expand $, strip \, fail on quotes, or execute
        # metacharacters in passphrases. Match under LC_ALL=C so UTF-8 locales
        # cannot widen [A-Za-z] or [[:space:]] to non-ASCII characters.
        _duplicati_env_match() {
          local LC_ALL=C
          [[ "$1" =~ ^[[:space:]]*(#.*)?$ ]] && return 2
          if [[ "$1" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            _duplicati_env_export="''${BASH_REMATCH[1]}"
            _duplicati_env_key="''${BASH_REMATCH[2]}"
            _duplicati_env_val="''${BASH_REMATCH[3]}"
            # Only a passphrase can hold outer blanks on purpose.
            if [ "$_duplicati_env_key" != DUPLICATI_PASSPHRASE ]; then
              _duplicati_env_val=$(_duplicati_trim_ws "$_duplicati_env_val")
            fi
            return 0
          fi
          return 1
        }
        while IFS= read -r _duplicati_env_line || [ -n "$_duplicati_env_line" ]; do
          _duplicati_env_line="''${_duplicati_env_line%$'\r'}"
          _duplicati_env_rc=0
          _duplicati_env_match "$_duplicati_env_line" || _duplicati_env_rc=$?
          if [ "$_duplicati_env_rc" -eq 2 ]; then
            continue
          elif [ "$_duplicati_env_rc" -eq 0 ]; then
            if [ -n "$_duplicati_env_export" ]; then
              export -- "$_duplicati_env_key=$_duplicati_env_val"
            else
              printf -v "$_duplicati_env_key" '%s' "$_duplicati_env_val"
            fi
          else
            echo "Duplicati R2: malformed line in environment file $env_file" >&2
            exit 1
          fi
        done <"$env_file"

        if [ -z "''${AWS_ACCESS_KEY_ID:-}" ] || [ -z "''${AWS_SECRET_ACCESS_KEY:-}" ]; then
          echo "Duplicati R2: AWS credentials missing" >&2
          exit 1
        fi

        endpoint_host=$(_duplicati_trim_ws "''${R2_S3_ENDPOINT:-}")
        r2_account_id=$(_duplicati_trim_ws "''${R2_ACCOUNT_ID:-}")
        if [ -z "$endpoint_host" ] && [ -n "$r2_account_id" ]; then
          endpoint_host="$r2_account_id.r2.cloudflarestorage.com"
        fi

        trimmed_endpoint_url=$(_duplicati_trim_ws "''${R2_S3_ENDPOINT_URL:-}")
        if [ -n "$trimmed_endpoint_url" ]; then
          export AWS_ENDPOINT_URL="$trimmed_endpoint_url"
        elif [ -n "$endpoint_host" ]; then
          export AWS_ENDPOINT_URL="https://$endpoint_host"
        elif [ -n "''${AWS_ENDPOINT_URL:-}" ] && [[ ''${AWS_ENDPOINT_URL@a} == *x* ]]; then
          trimmed_aws_endpoint_url=$(_duplicati_trim_ws "$AWS_ENDPOINT_URL")
          export AWS_ENDPOINT_URL="$trimmed_aws_endpoint_url"
        fi

        export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
        export AUTH_USERNAME="$AWS_ACCESS_KEY_ID"
        export AUTH_PASSWORD="$AWS_SECRET_ACCESS_KEY"

        if [ -z "''${AWS_REGION:-}" ] && [ -z "''${AWS_DEFAULT_REGION:-}" ]; then
          if [ -n "''${R2_REGION:-}" ]; then
            export AWS_REGION="''${R2_REGION}"
            export AWS_DEFAULT_REGION="''${R2_REGION}"
          else
            export AWS_REGION=auto
            export AWS_DEFAULT_REGION=auto
          fi
        fi

        encoded_subpath=$(jq -nr --arg s "$dest_subpath" '$s | @uri')

        _duplicati_extract_endpoint_host() {
          local LC_ALL=C
          local raw
          raw=$(_duplicati_trim_ws "$1")
          # Strip http(s):// case-insensitively, reject other schemes, drop path,
          # query, and fragment suffixes, and accept only host[:port] or [ipv6][:port].
          if [[ "$raw" =~ ^[Hh][Tt][Tt][Pp][Ss]?://(.*)$ ]]; then
            raw="''${BASH_REMATCH[1]}"
          elif [[ "$raw" =~ ^[A-Za-z0-9+.-]*:// ]]; then
            return 0
          fi
          raw="''${raw%%[/?#]*}"
          if [[ "$raw" =~ ^\[[0-9A-Fa-f:.]+\](:[0-9]+)?$ || "$raw" =~ ^[^][[:space:]\&@:/]+(:[0-9]+)?$ ]]; then
            printf '%s' "$raw"
          fi
        }

        server_host="$endpoint_host"
        if [ -z "$server_host" ]; then
          server_host=$(_duplicati_extract_endpoint_host "''${trimmed_endpoint_url:-''${AWS_ENDPOINT_URL:-}}")
        fi
        if [ -z "$server_host" ]; then
          echo "Duplicati R2: R2 endpoint missing" >&2
          exit 1
        fi
        server_param="&s3-server-name=$server_host"

        dest="s3://$bucket/$hostname/$encoded_subpath?use-ssl=true&s3-ext-disablehostprefixinjection=true&s3-disable-chunk-encoding=true&s3-client=minio''${server_param}"

        if [ -z "$(_duplicati_trim_ws "''${DUPLICATI_PASSPHRASE:-}")" ]; then
          echo "Duplicati R2: DUPLICATI_PASSPHRASE missing from environment" >&2
          exit 1
        fi
        export PASSPHRASE="''${DUPLICATI_PASSPHRASE}"
      '';

      restoreStateDirAcl = /* bash */ ''
        # If stateDirReadableBy is configured, the directory carries named-user
        # ACL entries plus an explicit m::r-x mask. SQLite databases that
        # duplicati-cli created or rotated during this run inherit the default
        # ACL but the kernel filters the inherited mask through the file's
        # create-mode group bits (0 for mode 0600), collapsing it to ---. The
        # tmpfiles A+ rule on <stateDir>/*/* only fires at activation, so the
        # gap is bridged here by reapplying m::r-x and the inherited
        # u:<user>:rX whenever named-user grants are present.
        if getfacl --omit-header -p "$state_dir" 2>/dev/null \
          | grep -qE '^(default:)?user:[^:]+:'; then
          setfacl -R -m m::r-x "$state_dir" || true
        fi
      '';

      backupScript = pkgs.writeShellApplication {
        name = "duplicati-r2-backup";
        runtimeInputs = targetInputs;
        text = /* bash */ ''
          ${targetSetup}
          path=$(jq -r '.path // empty' <<<"$target_json")
          if [ -z "$path" ]; then
            echo "Duplicati R2: target $slug missing path" >&2
            exit 1
          fi

          retention=$(jq -r '.retention // empty' <<<"$target_json")

          args=(
            backup "$dest" "$path"
            --backup-name="duplicati-r2-$db_slug"
            --dbpath="$db_path"
            --full-result
          )

          if [ -n "$retention" ]; then
            if [[ "$retention" == *:* ]]; then
              args+=("--retention-policy=$retention")
            else
              args+=("--keep-time=$retention")
            fi
          fi

          for arg in "''${extra_args[@]}"; do
            args+=("$arg")
          done

          set -- "''${args[@]}"
          rc=0
          ${cfg.package}/bin/duplicati-cli "$@" || rc=$?
          # Exit status 1 means the backup succeeded and no file had changed.
          if [ "$rc" -eq 1 ]; then
            rc=0
          fi

          ${restoreStateDirAcl}
          exit "$rc"
        '';
      };

      verifyScript = pkgs.writeShellApplication {
        name = "duplicati-r2-verify";
        runtimeInputs = targetInputs;
        text = /* bash */ ''
          ${targetSetup}
          args=(
            test "$dest" "''${DUPLICATI_R2_VERIFY_SAMPLES:-200}"
            --dbpath="$db_path"
          )
          for arg in "''${extra_args[@]}"; do
            args+=("$arg")
          done

          set -- "''${args[@]}"
          rc=0
          ${cfg.package}/bin/duplicati-cli "$@" || rc=$?

          ${restoreStateDirAcl}
          exit "$rc"
        '';
      };

      generatorScript = pkgs.writeShellApplication {
        name = "duplicati-r2-generate-units";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
          pkgs.systemd
        ];
        text = /* bash */ ''
                    set -euo pipefail

                    config_source="''${DUPLICATI_R2_CONFIG_SOURCE:?}"
                    config_dest="''${DUPLICATI_R2_CONFIG_DEST:?}"
                    backup_exec="''${DUPLICATI_R2_BACKUP_EXEC:?}"
                    verify_exec="''${DUPLICATI_R2_VERIFY_EXEC:?}"
                    default_bucket="''${DUPLICATI_R2_DEFAULT_BUCKET:-duplicati-nixos-backups}"
                    default_state_dir="''${DUPLICATI_R2_DEFAULT_STATE_DIR:-/var/lib/duplicati-r2}"
                    default_env_file="''${DUPLICATI_R2_DEFAULT_ENV_FILE:-/etc/duplicati/r2.env}"
                    verify_samples_default="''${DUPLICATI_R2_VERIFY_SAMPLES_DEFAULT:-200}"

                    unit_dir=/run/systemd/system
                    mkdir -p "$unit_dir"
                    mkdir -p "$(dirname "$config_dest")"
                    install -d -m 0700 "$(dirname "$config_dest")/locks"

                    if [ "$config_source" != "$config_dest" ]; then
                      if [ -s "$config_source" ]; then
                        install -D -m 0400 "$config_source" "$config_dest"
                      else
                        rm -f "$config_dest"
                      fi
                    fi

                    cleanup_units() {
                      local pattern="$1"
                      local unit
                      shopt -s nullglob
                      for unit in "$unit_dir"/$pattern; do
                        if [[ -e "$unit" ]]; then
                          local base
                          base="$(basename "$unit")"
                          if [[ "$base" == *.timer ]]; then
                            systemctl stop "$base" 2>/dev/null || true
                            systemctl disable --runtime "$base" 2>/dev/null || true
                          elif [[ "$base" == *.service ]]; then
                            systemctl stop "$base" 2>/dev/null || true
                            systemctl disable --runtime "$base" 2>/dev/null || true
                          fi
                          rm -f "$unit"
                        fi
                      done
                      shopt -u nullglob
                    }

                    fail_generation() {
                      cleanup_units 'duplicati-r2-backup-*.service'
                      cleanup_units 'duplicati-r2-backup-*.timer'
                      cleanup_units 'duplicati-r2-verify-*.service'
                      cleanup_units 'duplicati-r2-verify-*.timer'
                      systemctl daemon-reload
                      echo "$1" >&2
                      exit 1
                    }

                    # Append a sentinel so command substitution preserves trailing newlines.
                    jq_raw_field() {
                      local expr="$1"
                      shift
                      jq -j "($expr) // \"\" | tostring | . + \"x\"" "$@"
                    }

                    reject_newlines() {
                      local field="$1"
                      local value="$2"
                      if [[ "$value" == *$'\n'* || "$value" == *$'\r'* ]]; then
                        fail_generation "duplicati-r2 generator: $field contains a newline"
                      fi
                    }

                    # A trailing backslash in OnCalendar= makes systemd join the next line.
                    reject_trailing_backslash() {
                      local field="$1"
                      local value="$2"
                      if [[ "$value" == *\\ ]]; then
                        fail_generation "duplicati-r2 generator: $field ends with a backslash"
                      fi
                    }

                    escape_systemd_specifiers() {
                      printf '%s' "''${1//%/%%}"
                    }

                    systemd_env_line() {
                      local key="$1"
                      local value="$2"
                      value="''${value//\\/\\\\}"
                      value="''${value//\"/\\\"}"
                      value="''${value//%/%%}"
                      printf 'Environment="%s=%s"\n' "$key" "$value"
                    }

                    cleanup_units 'duplicati-r2-backup-*.service'
                    cleanup_units 'duplicati-r2-backup-*.timer'
                    cleanup_units 'duplicati-r2-verify-*.service'
                    cleanup_units 'duplicati-r2-verify-*.timer'

                    if [ ! -s "$config_dest" ]; then
                      systemctl daemon-reload
                      echo "duplicati-r2 generator: enabled but manifest $config_dest is missing or empty" >&2
                      exit 1
                    fi

                    mapfile -t entries < <(jq -r '.targets // {} | to_entries[] | @base64' "$config_dest")

                    bucket=$(jq_raw_field '.bucket' "$config_dest")
                    bucket="''${bucket%x}"
                    if [ -z "$bucket" ] || [ "$bucket" = "null" ]; then
                      bucket="$default_bucket"
                    fi

                    state_dir=$(jq_raw_field '.stateDir' "$config_dest")
                    state_dir="''${state_dir%x}"
                    if [ -z "$state_dir" ] || [ "$state_dir" = "null" ]; then
                      state_dir="$default_state_dir"
                    fi

                    env_file=$(jq_raw_field '.environmentFile' "$config_dest")
                    env_file="''${env_file%x}"
                    if [ -z "$env_file" ] || [ "$env_file" = "null" ]; then
                      env_file="$default_env_file"
                    fi

                    manifest_hostname=$(jq_raw_field '.hostname' "$config_dest")
                    manifest_hostname="''${manifest_hostname%x}"
                    if [ -z "$manifest_hostname" ] || [ "$manifest_hostname" = "null" ]; then
                      manifest_hostname=""
                    fi

                    verify_oncalendar=$(jq_raw_field '.verify.onCalendar' "$config_dest")
                    verify_oncalendar="''${verify_oncalendar%x}"
                    verify_samples=$(jq_raw_field '.verify.samples' "$config_dest")
                    verify_samples="''${verify_samples%x}"
                    if [ -z "$verify_samples" ] || [ "$verify_samples" = "null" ]; then
                      verify_samples="$verify_samples_default"
                    fi

                    reject_newlines "config path" "$config_dest"
                    reject_newlines "bucket" "$bucket"
                    reject_newlines "stateDir" "$state_dir"
                    reject_newlines "environmentFile" "$env_file"
                    reject_newlines "hostname" "$manifest_hostname"
                    reject_newlines "verify.onCalendar" "$verify_oncalendar"
                    reject_newlines "verify.samples" "$verify_samples"
                    reject_trailing_backslash "verify.onCalendar" "$verify_oncalendar"

                    mkdir -p "$state_dir"

                    declare -A seen_slugs=()
                    backup_timers=()
                    verify_timers=()

          for encoded in "''${entries[@]}"; do
            entry=$(echo "$encoded" | base64 --decode)
            slug=$(jq_raw_field '.key' <<<"$entry")
            slug="''${slug%x}"
            enable=$(echo "$entry" | jq -r '.value.enable')
            if [ "$enable" = "false" ]; then
              echo "duplicati-r2 generator: target $slug disabled, skipping" >&2
              continue
            fi
            reject_newlines "target key" "$slug"
            schedule=$(jq_raw_field '.value.onCalendar // .value.schedule' <<<"$entry")
            schedule="''${schedule%x}"
            reject_newlines "target $slug onCalendar" "$schedule"
            reject_trailing_backslash "target $slug onCalendar" "$schedule"
            [ -n "$schedule" ] || {
              echo "duplicati-r2 generator: target $slug missing onCalendar" >&2
              continue
            }

            # Match targetSetup/repair/restore/duplicati-r2-tools character-wise gsub so
            # multibyte characters collapse identically and db_slug collisions cannot
            # slip past the unit-slug collision check.
            slug_safe=$(jq -nr --arg s "$slug" '$s | gsub("[^A-Za-z0-9_\\-]"; "-")')
            while [ "''${slug_safe#-}" != "$slug_safe" ]; do slug_safe="''${slug_safe#-}"; done
            while [ "''${slug_safe%-}" != "$slug_safe" ]; do slug_safe="''${slug_safe%-}"; done
            if [ -z "$slug_safe" ]; then
              slug_safe="target"
            fi
            if [ -n "''${seen_slugs[$slug_safe]+x}" ]; then
              prev_slug="''${seen_slugs[$slug_safe]}"
              fail_generation "duplicati-r2 generator: targets '$prev_slug' and '$slug' collide on unit slug '$slug_safe'"
            fi
            seen_slugs[$slug_safe]="$slug"

            slug_desc=$(escape_systemd_specifiers "$slug")
            service="duplicati-r2-backup-$slug_safe.service"
            timer="duplicati-r2-backup-$slug_safe.timer"

                      cat > "$unit_dir/$service" <<EOF
          [Unit]
          Description=Duplicati R2 backup ($slug_desc)
          After=${generatedUnitAfter}${generatedUnitRequiresLine}
          Wants=network-online.target
          StartLimitBurst=3
          StartLimitIntervalSec=1h

          [Service]
          Type=oneshot
          Restart=on-failure
          RestartSec=10m
          $(systemd_env_line DUPLICATI_R2_CONFIG "$config_dest")
          $(systemd_env_line DUPLICATI_R2_TARGET "$slug")
          $(systemd_env_line DUPLICATI_R2_DEFAULT_BUCKET "$bucket")
          $(systemd_env_line DUPLICATI_R2_DEFAULT_STATE_DIR "$state_dir")
          $(systemd_env_line DUPLICATI_R2_DEFAULT_ENV_FILE "$env_file")
          $(if [ -n "$manifest_hostname" ]; then systemd_env_line DEFAULT_HOSTNAME "$manifest_hostname"; fi)
          ExecStart=$backup_exec
          EOF

                      cat > "$unit_dir/$timer" <<EOF
          [Unit]
          Description=Schedule Duplicati R2 backup ($slug_desc)

          [Timer]
          OnCalendar=$schedule
          Persistent=true
          Unit=$service

          [Install]
          WantedBy=timers.target
          EOF

                      backup_timers+=("$timer")

            if [ -n "$verify_oncalendar" ]; then
              verify_service="duplicati-r2-verify-$slug_safe.service"
              verify_timer="duplicati-r2-verify-$slug_safe.timer"

                        cat > "$unit_dir/$verify_service" <<EOF
          [Unit]
          Description=Duplicati R2 verification ($slug_desc)
          After=${generatedUnitAfter}${generatedUnitRequiresLine}
          Wants=network-online.target

          [Service]
          Type=oneshot
          $(systemd_env_line DUPLICATI_R2_CONFIG "$config_dest")
          $(systemd_env_line DUPLICATI_R2_TARGET "$slug")
          $(systemd_env_line DUPLICATI_R2_DEFAULT_BUCKET "$bucket")
          $(systemd_env_line DUPLICATI_R2_DEFAULT_STATE_DIR "$state_dir")
          $(systemd_env_line DUPLICATI_R2_DEFAULT_ENV_FILE "$env_file")
          $(systemd_env_line DUPLICATI_R2_VERIFY_SAMPLES "$verify_samples")
          $(if [ -n "$manifest_hostname" ]; then systemd_env_line DEFAULT_HOSTNAME "$manifest_hostname"; fi)
          ExecStart=$verify_exec
          EOF

                        cat > "$unit_dir/$verify_timer" <<EOF
          [Unit]
          Description=Schedule Duplicati R2 verification ($slug_desc)

          [Timer]
          OnCalendar=$verify_oncalendar
          Persistent=true
          Unit=$verify_service

          [Install]
          WantedBy=timers.target
          EOF

                        verify_timers+=("$verify_timer")
                      fi
                    done

                    systemctl daemon-reload

                    if [ "''${#backup_timers[@]}" -eq 0 ]; then
                      if jq -e '.targets | type == "object" and length > 0 and all(.[]; .enable == false)' "$config_dest" >/dev/null; then
                        echo "duplicati-r2 generator: all targets explicitly disabled, backups paused" >&2
                        exit 0
                      fi
                      echo "duplicati-r2 generator: enabled but generated zero backup timers, check manifest targets" >&2
                      exit 1
                    fi

                    for timer in "''${backup_timers[@]}"; do
                      if ! systemctl enable --runtime "$timer" >/dev/null; then
                        echo "Failed to enable systemd timer $timer" >&2
                        exit 1
                      fi
                      if ! systemctl start "$timer" >/dev/null; then
                        echo "Failed to start systemd timer $timer" >&2
                        exit 1
                      fi
                    done

                    for timer in "''${verify_timers[@]}"; do
                      if ! systemctl enable --runtime "$timer" >/dev/null; then
                        echo "Failed to enable systemd timer $timer" >&2
                        exit 1
                      fi
                      if ! systemctl start "$timer" >/dev/null; then
                        echo "Failed to start systemd timer $timer" >&2
                        exit 1
                      fi
                    done
        '';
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
