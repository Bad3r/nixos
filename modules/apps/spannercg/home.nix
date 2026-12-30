_: {
  flake.homeManagerModules.apps.spannercg =
    {
      config,
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.spannercgIndex;
      spannercgEnabled = lib.attrByPath [ "programs" "spannercg" "extended" "enable" ] false osConfig;
      scipPythonEnabled = lib.attrByPath [ "programs" "scip-python" "extended" "enable" ] false osConfig;
      anyScipPython = lib.any (repo: repo.scipPython) (lib.attrValues cfg.repositories);
      relativeRepoPaths = lib.attrNames (
        lib.filterAttrs (_name: repo: !(lib.hasPrefix "/" repo.path)) cfg.repositories
      );
      watchedHeadLogs = map (repo: "${repo.path}/.git/logs/HEAD") (
        lib.filter (repo: repo.watchGitHead) (lib.attrValues cfg.repositories)
      );
      reindexScript = import ./_reindex.nix {
        inherit lib pkgs;
        inherit (cfg) configFile repositories;
        spannercgPackage = osConfig.programs.spannercg.extended.package;
        extractorRev = osConfig.programs.spannercg.extended.package.src.rev;
        scipPythonPackage =
          if anyScipPython && scipPythonEnabled then
            osConfig.programs."scip-python".extended.package
          else
            null;
      };
    in
    {
      options.services.spannercgIndex = {
        enable = lib.mkEnableOption "automated SpannerCG repository reindexing";

        interval = lib.mkOption {
          type = lib.types.str;
          default = "30m";
          description = "How often the systemd user timer checks configured repositories for drift.";
        };

        onStartupSec = lib.mkOption {
          type = lib.types.str;
          default = "3m";
          description = "Delay after the systemd user manager starts before the first reindex check.";
        };

        configFile = lib.mkOption {
          type = lib.types.str;
          default = "${config.xdg.configHome}/spannercg/config.json";
          description = "SpannerCG config file whose mtime is touched after a successful sync or rebuild so running MCP servers reload handles.";
        };

        repositories = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                path = lib.mkOption {
                  type = lib.types.str;
                  description = "Absolute path to the git checkout to index.";
                };

                scipPython = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                  description = "Whether to generate a Python SCIP index before syncing or rebuilding.";
                };

                requireExcludeSecrets = lib.mkOption {
                  type = lib.types.bool;
                  default = true;
                  description = "Refuse to index unless spannercg.json excludes \"secrets/\".";
                };

                watchGitHead = lib.mkOption {
                  type = lib.types.bool;
                  default = true;
                  description = "Watch .git/logs/HEAD with a systemd user path unit to trigger reindexing after commits or pulls. A linked worktree has no such file, so only the timer covers it.";
                };
              };
            }
          );
          default = { };
          description = "Repositories maintained by spannercg-reindex.";
        };
      };

      config = lib.mkIf cfg.enable {
        assertions = [
          {
            assertion = spannercgEnabled;
            message = "services.spannercgIndex.enable requires programs.spannercg.extended.enable = true.";
          }
          {
            assertion = !anyScipPython || scipPythonEnabled;
            message = "services.spannercgIndex repositories with scipPython = true require programs.\"scip-python\".extended.enable = true.";
          }
          {
            assertion = cfg.repositories != { };
            message = "services.spannercgIndex.enable requires at least one entry in services.spannercgIndex.repositories.";
          }
          {
            assertion = relativeRepoPaths == [ ];
            message = "services.spannercgIndex.repositories paths must be absolute; got relative path(s) for: ${lib.concatStringsSep ", " relativeRepoPaths}.";
          }
        ];

        home.packages = [ reindexScript ];

        systemd.user = {
          services.spannercg-reindex = {
            Unit = {
              Description = "Reindex configured SpannerCG repositories";
              # Hitting the start limit would fail the path unit, which then stops watching.
              StartLimitIntervalSec = 0;
            };
            Service = {
              Type = "oneshot";
              TimeoutStartSec = "15m";
              Nice = 10;
              IOSchedulingClass = "idle";
              RuntimeDirectory = "spannercg-reindex";
              # Coalesces a burst of commits into one run.
              ExecStartPre = "${lib.getExe' pkgs.coreutils "sleep"} 10";
              ExecStart = lib.getExe reindexScript;
            };
          };

          timers.spannercg-reindex = {
            Unit.Description = "Periodic SpannerCG reindex check (every ${cfg.interval})";
            Timer = {
              OnStartupSec = cfg.onStartupSec;
              OnUnitActiveSec = cfg.interval;
              RandomizedDelaySec = "1m";
            };
            Install.WantedBy = [ "timers.target" ];
          };

          paths.spannercg-reindex = lib.mkIf (watchedHeadLogs != [ ]) {
            Unit.Description = "Trigger SpannerCG reindex when git HEAD moves";
            Path = {
              PathModified = watchedHeadLogs;
              Unit = "spannercg-reindex.service";
            };
            Install.WantedBy = [ "default.target" ];
          };
        };
      };
    };
}
