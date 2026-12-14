/*
  Package: herdr-app
  Description: Herdr desktop app for terminals and coding agents.
  Homepage: https://github.com/herdrdev/herdr-app
  Documentation: https://github.com/herdrdev/herdr-app/tree/main/docs
  Repository: https://github.com/herdrdev/herdr-app

  Notes:
    * The llm-agents package builds with updates and usage collection off.
    * The package wrapper appends its bundled herdr-core to PATH, so the app never runs the core installer.
*/
{ inputs, ... }:
{
  flake.nixosModules.apps.herdr-app =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.herdr-app.extended;
    in
    {
      options.programs.herdr-app.extended = {
        enable = lib.mkEnableOption "the Herdr desktop app";
        package = lib.mkOption {
          type = lib.types.package;
          default = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.herdr-app;
          defaultText = lib.literalExpression "inputs.llm-agents.packages.\${system}.herdr-app";
          description = "The Herdr desktop app package to use.";
        };
      };
      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
