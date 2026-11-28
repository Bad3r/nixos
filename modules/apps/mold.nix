/*
  Package: mold
  Description: Modern high-performance ELF linker.
  Homepage: https://github.com/rui314/mold
  Documentation: https://github.com/rui314/mold#readme
  Repository: https://github.com/rui314/mold

  Summary:
    * Replaces standard ELF linkers (GNU ld, gold, lld) with significantly faster link times.
    * Designed for quick developer iterations on multi-threaded multicore systems.

  Options:
    -v, --version: Report version information.
    -V: Report version and target information.
    -Bsymbolic: Bind references to global symbols locally.
    -C <dir>, --directory <dir>: Change to directory before linking.
    -E, --export-dynamic: Export symbols to the dynamic symbol table.
    -I <file>, --dynamic-linker <file>: Set dynamic linker path.
    -L <dir>, --library-path <dir>: Add directory to library search path.
    -M, --print-map: Write link map to standard output.
    -S, --strip-debug: Strip debug sections from output.
    -o <file>: Set output file name.
    -run <cmd>...: Run command with mold injected as the default linker.
*/
_:
let
  MoldModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.mold.extended;
    in
    {
      options.programs.mold.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable mold.";
        };

        package = lib.mkPackageOption pkgs "mold" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.mold = MoldModule;
}
