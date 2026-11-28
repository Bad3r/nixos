/*
  Package: sccache
  Description: Compiler cache with support for distributed and cloud storage.
  Homepage: https://github.com/mozilla/sccache
  Documentation: https://github.com/mozilla/sccache#readme
  Repository: https://github.com/mozilla/sccache

  Summary:
    * Caches compilation artifacts for C, C++, Rust, and CUDA compilers.
    * Supports local disk storage as well as cloud object storage (S3, GCS, Redis, Memcached).

  Options:
    -s, --show-stats: Show cache statistics.
    --show-adv-stats: Show advanced cache statistics.
    --start-server: Start background compiler cache server.
    --stop-server: Stop background compiler cache server.
    -z, --zero-stats: Zero statistics counters.
    --dist-auth: Authenticate for distributed compilation.
    --dist-status: Show status of the distributed client.
    --stats-format <fmt>: Set output format of statistics (text or json).
*/
_:
let
  SccacheModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.sccache.extended;
    in
    {
      options.programs.sccache.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable sccache.";
        };

        package = lib.mkPackageOption pkgs "sccache" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.sccache = SccacheModule;
}
