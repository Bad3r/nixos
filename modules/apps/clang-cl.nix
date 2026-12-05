/*
  Package: clang-cl
  Description: MSVC-compatible driver of the LLVM C and C++ compiler (cl.exe command-line syntax), taken from the unwrapped clang.
  Homepage: https://clang.llvm.org/
  Documentation: https://clang.llvm.org/docs/UsersManual.html#clang-cl
  Repository: https://github.com/llvm/llvm-project/tree/main/clang

  Summary:
    * Compiles C and C++ with cl.exe-style flags for x86_64-pc-windows-msvc.
    * Used by cargo-xwin and CMake to build C dependencies against an xwin SDK.
    * Ships only the clang-cl binary, so the Nix-wrapped clang keeps its place on PATH.

  Options:
    /winsysroot <dir>: Point at a Windows SDK and CRT tree, such as one splatted by xwin.
    --target=<triple>: Select the target triple for cross compilation.
*/
{
  flake.nixosModules.apps.clang-cl =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.clang-cl.extended;
    in
    {
      options.programs.clang-cl.extended = {
        enable = lib.mkEnableOption "clang-cl";
        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.runCommand "clang-cl-${pkgs.llvmPackages.clang-unwrapped.version}" { } ''
            mkdir -p $out/bin
            ln -s ${lib.getBin pkgs.llvmPackages.clang-unwrapped}/bin/clang-cl $out/bin/clang-cl
          '';
          defaultText = lib.literalExpression "pkgs.runCommand \"clang-cl\" { } \"...\"";
          description = "The clang-cl package: a symlink to the unwrapped clang-cl binary.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
