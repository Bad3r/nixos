/*
  Package: nrun
  Description: Run nixpkgs packages with unfree packages allowed by default.
  Documentation: https://nix.dev/manual/nix/latest/command-ref/new-cli/nix3-run
  Repository: https://github.com/Bad3r/nixos

  Options:
    -h: Show usage information.
    --help: Show usage information.
    --: Stop option parsing and treat the next argument as the package attribute.
*/
_:
let
  NrunModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.nrun.extended;

      nrunWrapper = pkgs.writeShellApplication {
        name = "nrun";
        runtimeInputs = [ config.nix.package ];
        text = builtins.readFile ./_nrun.sh;
      };
    in
    {
      options.programs.nrun.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable the nrun nixpkgs runner wrapper.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = nrunWrapper;
          defaultText = lib.literalExpression "pkgs.writeShellApplication { name = \"nrun\"; ... }";
          description = "Derivation providing the nrun wrapper.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.nrun = NrunModule;
}
