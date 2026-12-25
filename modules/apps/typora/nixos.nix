/*
  Package: typora
  Description: Minimalist Markdown editor with live inline preview.
  Homepage: https://typora.io/
  Documentation: https://support.typora.io/
  Repository: nil

  Summary:
    * Renders Markdown inline as it is typed, with no separate preview pane.
    * Exports documents to PDF, HTML, Word, and other formats, with pandoc handling the extra ones.

  Notes:
    * Home Manager (home.nix) generates a VS Code Dark 2026 theme from Stylix and sets it as the
      default in Typora's profile.data.
*/
_:
let
  TyporaModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.typora.extended;
    in
    {
      options.programs.typora.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable Typora.";
        };

        package = lib.mkPackageOption pkgs "typora" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  nixpkgs.allowedUnfreePackages = [ "typora" ];
  flake.nixosModules.apps.typora = TyporaModule;
}
