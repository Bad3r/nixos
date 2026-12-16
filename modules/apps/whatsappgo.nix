/*
  Package: whatsappgo
  Description: Native WhatsApp client for Linux.
  Homepage: https://github.com/shukiv/whatsappgo
  Documentation: https://github.com/shukiv/whatsappgo#readme
  Repository: https://github.com/shukiv/whatsappgo

  Summary:
    * Provides a Qt desktop client, a local daemon, and a command-line client with previews, bug reports, and runtime updates disabled.
*/
_:
let
  WhatsAppGoModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.whatsappgo.extended;
    in
    {
      options.programs.whatsappgo.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable whatsappgo.";
        };

        package = lib.mkPackageOption pkgs "whatsappgo" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  perSystem = { pkgs, ... }: {
    packages.whatsappgo = pkgs.callPackage ../../packages/whatsappgo { };
  };

  flake.nixosModules.apps.whatsappgo = WhatsAppGoModule;
}
