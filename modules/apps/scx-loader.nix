/*
  Package: scx-loader
  Description: D-Bus daemon that starts, stops, and switches sched_ext BPF CPU schedulers.
  Homepage: https://github.com/sched-ext/scx-loader
  Documentation: https://github.com/sched-ext/scx-loader/blob/main/crates/scx_loader/configuration.md
  Repository: https://github.com/sched-ext/scx-loader

  Summary:
    * Starts the configured default scheduler at boot; the kernel falls back to EEVDF when it exits.
    * Ships the scx.rustscheds schedulers (scx_cosmos, scx_lavd, scx_bpfland, and others).

  Options:
    scxctl get: Show the running scheduler and mode.
    scxctl switch --sched lavd --mode gaming: Swap schedulers at runtime.
    scxctl stop: Return to the kernel scheduler until the next restore or boot.
    scxctl restore: Restart the configured default.
*/
_:
let
  ScxLoaderModule =
    {
      config,
      lib,
      ...
    }:
    let
      cfg = config.services."scx-loader".extended;
    in
    {
      options.services."scx-loader".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable scx-loader.";
        };
      };

      config = lib.mkIf cfg.enable {
        services.scx-loader = {
          enable = true;
          config = {
            default_sched = "scx_cosmos";
            # LowLatency passes -s 700 -m performance -w: it keeps tasks on the
            # P-cores (CPUs 0-7 on the 285K) before spilling to E-cores.
            default_mode = "LowLatency";
          };
        };
      };
    };
in
{
  flake.nixosModules.apps."scx-loader" = ScxLoaderModule;
}
