/*
  Package: litert-lm
  Description: Google's runtime and OpenAI-compatible server for .litertlm language models.
  Homepage: https://ai.google.dev/edge/litert-lm/overview
  Documentation: https://github.com/google-ai-edge/LiteRT-LM/tree/main/docs
  Repository: https://github.com/google-ai-edge/LiteRT-LM

  Summary:
    * Runs mixture-of-experts models larger than VRAM by staging the overflow experts from pinned RAM.
    * Serves Chat Completions, Responses, and Embeddings on loopback.

  Options:
    serve: Start the OpenAI-compatible server.
    run <model>: Chat with a model in the terminal.
    benchmark <model>: Measure prefill and decode speed.

  Notes:
    * The server has no API key and reads file:// image URLs, so it stays on loopback.
    * It keeps one conversation cached; a second client makes it read the whole history again.
*/
_: {
  nixpkgs.allowedUnfreePackages = [
    "nvidia-cuda-runtime-cu12"
    "tensorrt-rtx-cu12-libs"
  ];

  flake.nixosModules.apps.litert-lm =
    {
      config,
      lib,
      pkgs,
      utils,
      ...
    }:
    let
      cfg = config.programs.litert-lm.extended;
      stateDir = "/var/cache/litert-lm";
      modelDir = "${stateDir}/models/${cfg.model.name}";
      serverPort = cfg.port + 1;
      serverConfig = (pkgs.formats.json { }).generate "litert-lm-config.json" {
        default = { };
        models.${cfg.model.name} = {
          backend = "npu";
          max_num_tokens = cfg.model.contextSize;
          speculative_decoding = "adaptive";
        };
      };
      hardening = {
        User = "litert-lm";
        Group = "litert-lm";
        CacheDirectory = "litert-lm";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectSystem = "strict";
        RestrictSUIDSGID = true;
      };
    in
    {
      options.programs.litert-lm.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable the LiteRT-LM server.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.callPackage ../../packages/litert-lm { };
          defaultText = lib.literalExpression "pkgs.callPackage ../../packages/litert-lm { }";
          description = "The LiteRT-LM package to use.";
        };

        port = lib.mkOption {
          type = lib.types.port;
          default = 9379;
          description = "Loopback port clients use. The server itself listens on the next port.";
        };

        idleTimeout = lib.mkOption {
          type = lib.types.str;
          default = "30min";
          description = "Time without a connection after which the server stops and frees its VRAM and RAM.";
        };

        model = {
          name = lib.mkOption {
            type = lib.types.str;
            default = "gemma-4-26b-a4b";
            description = "Model name clients request.";
          };

          url = lib.mkOption {
            type = lib.types.str;
            default = "https://huggingface.co/litert-community/gemma-4-26B-A4B-it-litert-lm/resolve/788bd329d7d49457da2750fc83897fb99abce641/gemma-4-26B-A4B-it.litertlm";
            description = "Address of the .litertlm file, downloaded outside the store on first use.";
          };

          sha256 = lib.mkOption {
            type = lib.types.strMatching "[0-9a-f]{64}";
            default = "458a7fef09df6f761e8319d6114db2993f0d858b5adc536b93bf8b51a597bc7e";
            description = "SHA-256 of the model file, in hexadecimal.";
          };

          contextSize = lib.mkOption {
            type = lib.types.ints.positive;
            default = 65536;
            description = ''
              Context window in tokens. The default is the most this model file accepts on the
              NVIDIA backend, which silently caps a larger value.
            '';
          };
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];

        users.users.litert-lm = {
          isSystemUser = true;
          group = "litert-lm";
        };
        users.groups.litert-lm = { };

        systemd = {
          tmpfiles.rules = [
            "d ${stateDir} 0755 litert-lm litert-lm - -"
            "d ${stateDir}/models 0755 litert-lm litert-lm - -"
            "d ${modelDir} 0755 litert-lm litert-lm - -"
          ];

          sockets.litert-lm-proxy = {
            description = "LiteRT-LM API socket";
            wantedBy = [ "sockets.target" ];
            listenStreams = [ "127.0.0.1:${toString cfg.port}" ];
            # A connection left queued by a failed start would retrigger the services in a loop.
            socketConfig.FlushPending = true;
          };

          services = {
            # LiteRT-LM never unloads a model; the proxy's idle exit stops the server instead.
            litert-lm-proxy = {
              description = "LiteRT-LM on-demand proxy";
              bindsTo = [ "litert-lm.service" ];
              after = [ "litert-lm.service" ];
              startLimitIntervalSec = 0;
              serviceConfig = {
                ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd --exit-idle-time=${cfg.idleTimeout} 127.0.0.1:${toString serverPort}";
                DynamicUser = true;
                IPAddressAllow = "localhost";
                IPAddressDeny = "any";
              };
            };

            litert-lm = {
              description = "LiteRT-LM server";
              requires = [ "litert-lm-model.service" ];
              after = [ "litert-lm-model.service" ];
              unitConfig.StopWhenUnneeded = true;
              environment = {
                HOME = stateDir;
                LITERT_LM_DIR = stateDir;
                PYTHONUNBUFFERED = "1";
              };
              serviceConfig = hardening // {
                ExecStart = utils.escapeSystemdExecArgs [
                  (lib.getExe cfg.package)
                  "serve"
                  "--config"
                  serverConfig
                  "--host"
                  "127.0.0.1"
                  "--port"
                  (toString serverPort)
                ];
                # The proxy connects as soon as this unit counts as started. The server lists its
                # models before loading one, so this wait never covers the model load.
                ExecStartPost = "${lib.getExe pkgs.curl} --silent --fail --output /dev/null --retry 60 --retry-delay 1 --retry-connrefused http://127.0.0.1:${toString serverPort}/v1/models";
                IPAddressAllow = "localhost";
                IPAddressDeny = "any";
              };
            };

            litert-lm-model = {
              description = "Download the LiteRT-LM model";
              wants = [ "network-online.target" ];
              after = [ "network-online.target" ];
              path = [ pkgs.curl ];
              serviceConfig = hardening // {
                Type = "oneshot";
                TimeoutStartSec = "infinity";
              };
              script = ''
                cd ${lib.escapeShellArg modelDir}
                verify() {
                  echo "${cfg.model.sha256}  model.litertlm.part" | sha256sum --check --status
                }
                if [ ! -e model.litertlm ] || [ ! -e installed.sha256 ] ||
                  [ "$(<installed.sha256)" != "${cfg.model.sha256}" ]; then
                  # A complete .part file is either copied in by hand or left by an interrupted run.
                  if [ ! -e model.litertlm.part ] || ! verify; then
                    # Only a download of this same model can be resumed.
                    if [ ! -e part.sha256 ] || [ "$(<part.sha256)" != "${cfg.model.sha256}" ]; then
                      rm -f model.litertlm.part
                      echo "${cfg.model.sha256}" >part.sha256
                    fi
                    curl --fail --location --silent --show-error --retry 5 --continue-at - \
                      --output model.litertlm.part ${lib.escapeShellArg cfg.model.url}
                    if ! verify; then
                      echo "model.litertlm.part does not match its SHA-256; delete it and start this unit again" >&2
                      exit 1
                    fi
                  fi
                  mv model.litertlm.part model.litertlm
                  rm -f part.sha256
                  echo "${cfg.model.sha256}" >installed.sha256
                fi
                # LiteRT-LM refuses to load, rather than rebuild, GPU plans made before the file's last change.
                stamp=$(stat --format='%i %s %.9Y %.9Z' model.litertlm)
                if [ ! -e compiled.stamp ] || [ "$(<compiled.stamp)" != "$stamp" ]; then
                  rm -rf litert_nvidia_dispatch_runtime_cache litert_nvidia_tensorrt_aot_cache mem ./*.xnnpack_cache
                  echo "$stamp" >compiled.stamp
                fi
              '';
            };
          };
        };
      };
    };
}
