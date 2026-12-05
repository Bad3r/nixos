/*
  Package: lld
  Description: LLVM linker providing ld.lld and the MSVC-compatible lld-link.
  Homepage: https://lld.llvm.org/
  Documentation: https://lld.llvm.org/
  Repository: https://github.com/llvm/llvm-project/tree/main/lld

  Summary:
    * Links ELF, COFF, Mach-O, and WebAssembly objects.
    * lld-link replaces link.exe for Windows targets.

  Options:
    lld-link: MSVC-style linker driver for COFF output.
    ld.lld: GNU-style linker driver for ELF output.
*/
{
  flake.nixosModules.apps.lld =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.lld.extended;
    in
    {
      options.programs.lld.extended = {
        enable = lib.mkEnableOption "lld";
        package = lib.mkPackageOption pkgs "lld" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
