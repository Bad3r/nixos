/*
  Package: gcc
  Description: GNU Compiler Collection including C, C++, and other frontends.
  Homepage: https://gcc.gnu.org/
  Documentation: https://gcc.gnu.org/onlinedocs/
  Repository: https://gcc.gnu.org/git/gcc.git

  Summary:
    * Provides the GNU toolchain for compiling C, C++, Objective-C, Fortran, Ada, Go, and D depending on enabled frontends.
    * Includes `gcc`, `g++`, and related utilities such as `gcov`, `gprof`, and `cpp` for development, profiling, and preprocessing.

  Notes:
    * The `cc` alias is removed: `cc` is the Claude Code launcher
      (modules/agents/claude-code/_launcher.nix). modules/apps/gcc/home.nix points
      build tools that default to `cc` at gcc.

  Options:
    -O[0-3,s,g]: Control optimization level (from none to aggressive size/performance tuning).
    -g, -ggdb: Emit debug symbols for use with debuggers.
    -Wall, -Wextra: Enable broad warning categories to catch defects early.
    -I <dir>, -L <dir>: Add include or library search paths.
    --std=<dialect>: Compile using a specific language standard (e.g. `--std=c17`, `--std=gnu++20`).
*/
_:
let
  GccModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.gcc.extended;
    in
    {
      options.programs.gcc.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable gcc.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.gcc.overrideAttrs (old: {
            postFixup = (old.postFixup or "") + ''
              rm "$out/bin/cc"
            '';
          });
          defaultText = lib.literalExpression "pkgs.gcc without bin/cc";
          description = "The gcc package to use.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.gcc = GccModule;
}
