/*
  Package: mangohud
  Description: Vulkan and OpenGL overlay showing fps, frametime, and CPU and GPU load.
  Homepage: https://github.com/flightlessmango/MangoHud
  Documentation: https://github.com/flightlessmango/MangoHud#readme
  Repository: https://github.com/flightlessmango/MangoHud

  Summary:
    * Draws a performance HUD over Vulkan and OpenGL games.
    * Logs frametime and hardware metrics for benchmarking.

  Options:
    mangohud <command>: Launch a command with the overlay injected.
    MANGOHUD_CONFIG=<keys>: Set overlay options inline, for example `fps_limit=144`.
*/
{
  flake.nixosModules.apps.mangohud =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.mangohud.extended;
    in
    {
      options.programs.mangohud.extended = {
        enable = lib.mkEnableOption "mangohud";
        package = lib.mkPackageOption pkgs "mangohud" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
