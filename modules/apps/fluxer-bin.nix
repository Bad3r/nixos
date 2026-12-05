/*
  Package: fluxer-bin
  Description: Free and open source instant messaging and VoIP chat app (stable channel).
  Homepage: https://fluxer.app
  Documentation: https://fluxer.app/blog
  Repository: https://github.com/fluxerapp/fluxer
*/
{
  flake.nixosModules.apps.fluxer-bin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.fluxer-bin.extended;
    in
    {
      options.programs.fluxer-bin.extended = {
        enable = lib.mkEnableOption "Fluxer desktop chat client";
        package = lib.mkPackageOption pkgs "fluxer-bin" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
