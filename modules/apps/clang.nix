/*
  Package: clang
  Description: LLVM C, C++, and Objective-C compiler front end, wrapped for Nix (provides clang and clang++).
  Homepage: https://clang.llvm.org/
  Documentation: https://clang.llvm.org/docs/
  Repository: https://github.com/llvm/llvm-project/tree/main/clang

  Summary:
    * Compiles C and C++ for native and cross targets, including x86_64-pc-windows-msvc.
    * Pairs with lld and xwin for Windows cross builds.

  Options:
    --target=<triple>: Select the target triple for cross compilation.
    -fuse-ld=lld: Link with lld instead of the default linker.
*/
{
  flake.nixosModules.apps.clang =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.clang.extended;
    in
    {
      options.programs.clang.extended = {
        enable = lib.mkEnableOption "clang";
        package = lib.mkPackageOption pkgs "clang" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
