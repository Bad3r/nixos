/*
  Package: llvm
  Description: LLVM compiler infrastructure tools, including the llvm-* binutils replacements.
  Homepage: https://llvm.org/
  Documentation: https://llvm.org/docs/CommandGuide/
  Repository: https://github.com/llvm/llvm-project/tree/main/llvm

  Summary:
    * Ships the 91 tools in the default output, such as llvm-ar, llvm-nm, llvm-objdump, llvm-readobj, and llvm-strip.
    * llvm-lib is the lib.exe-compatible archiver for Windows targets.

  Options:
    llvm-lib: MSVC-style archiver driver for COFF output.
    llvm-ar: GNU-style archiver driver.
*/
{
  flake.nixosModules.apps.llvm =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.llvm.extended;
    in
    {
      options.programs.llvm.extended = {
        enable = lib.mkEnableOption "llvm";
        package = lib.mkPackageOption pkgs "llvm" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
