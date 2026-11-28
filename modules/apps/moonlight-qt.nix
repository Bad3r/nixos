/*
  Package: moonlight-qt
  Description: Open-source GameStream and Sunshine client for low-latency desktop and game streaming.
  Homepage: https://moonlight-stream.org
  Documentation: https://github.com/moonlight-stream/moonlight-docs/wiki
  Repository: https://github.com/moonlight-stream/moonlight-qt

  Summary:
    * Connects to Sunshine and NVIDIA GameStream hosts with hardware-accelerated video decode.
    * Forwards keyboard, mouse, audio, and controller input over encrypted streams.
*/
_:
let
  MoonlightQtModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."moonlight-qt".extended;
    in
    {
      options.programs."moonlight-qt".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable Moonlight Qt.";
        };

        package = lib.mkPackageOption pkgs "moonlight-qt" { };

        capSysNice = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to grant CAP_SYS_NICE to Moonlight Qt for smoother frame pacing.";
        };
      };

      config = lib.mkIf cfg.enable {
        programs.moonlight-qt = {
          enable = true;
          inherit (cfg) package capSysNice;
        };
      };
    };
in
{
  flake.nixosModules.apps."moonlight-qt" = MoonlightQtModule;
}
