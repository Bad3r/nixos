/*
  Package: gcc
  Description: GNU Compiler Collection.
  Homepage: https://gcc.gnu.org/
*/

_: {
  flake.homeManagerModules.apps.gcc =
    {
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      nixosEnabled = lib.attrByPath [ "programs" "gcc" "extended" "enable" ] false osConfig;
    in
    {
      config = lib.mkIf nixosEnabled {
        programs.gcc = {
          enable = true;
          package = null;
        };

        # `cc` is the Claude Code launcher, so tools that fall back to it need a
        # compiler named. CC covers make, CMake, Meson, and the cc crate; rustc
        # links through `cc` without reading CC, and Cargo's variable overrides a
        # project's own `linker` setting. A dev shell's stdenv resets CC.
        home.sessionVariables = {
          CC = "gcc";
          "CARGO_TARGET_${pkgs.stdenv.hostPlatform.rust.cargoEnvVarTarget}_LINKER" = "gcc";
        };
      };
    };
}
