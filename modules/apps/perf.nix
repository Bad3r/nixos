/*
  Package: perf
  Description: Linux performance counter profiler and tracer.
  Homepage: https://perf.wiki.kernel.org/
  Documentation: https://man7.org/linux/man-pages/man1/perf.1.html
  Repository: https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/tree/tools/perf

  Summary:
    * Samples hardware counters, tracepoints, kprobes, and uprobes to profile CPU, cache, scheduler, memory, and lock behavior.
    * Records to `perf.data` for offline `report`, `annotate`, and `script` analysis, or counts events live with `stat` and `top`.

  Options:
    stat <cmd>: Count events for a command.
    record -g <cmd>: Sample with call graphs into perf.data.
    report: Browse the recorded profile.
    top: Live system profile.
*/
_:
let
  PerfModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.perf.extended;
    in
    {
      options.programs.perf.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable perf.";
        };

        package = lib.mkPackageOption pkgs "perf" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.perf = PerfModule;
}
