/*
  Package: obs-studio
  Description: Free and open source software for video recording and live streaming.
  Homepage: https://obsproject.com/
  Documentation: https://obsproject.com/kb/
  Repository: https://github.com/obsproject/obs-studio

  Summary:
    * Records the screen or a single game window to a file, hardware-encoded on the NVIDIA GPU through NVENC.
    * Captures Vulkan and OpenGL games directly through obs-vkcapture, launched with `obs-gamecapture %command%` in Steam.

  Notes:
    * obs-pipewire-audio-capture adds per-application audio sources to the PipeWire session.
    * Steam's FHS environment gets the obs-vkcapture layer so Proton games see it.
*/
_:
let
  ObsStudioModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.obs-studio.extended;
      wrapped = pkgs.wrapOBS.override { obs-studio = cfg.package; } { inherit (cfg) plugins; };
      vkcapture = lib.findFirst (p: (p.pname or "") == "obs-vkcapture") null cfg.plugins;
    in
    {
      options.programs.obs-studio.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable OBS Studio.";
        };

        package = lib.mkPackageOption pkgs "obs-studio" { };

        plugins = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = with pkgs.obs-studio-plugins; [
            obs-vkcapture
            obs-pipewire-audio-capture
          ];
          defaultText = lib.literalExpression "with pkgs.obs-studio-plugins; [ obs-vkcapture obs-pipewire-audio-capture ]";
          description = "OBS plugins wrapped into the installed package.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ wrapped ];

        # Steam's FHS environment hides the host's Vulkan layers from games.
        programs.steam.extraPackages = lib.mkIf (config.programs.steam.enable && vkcapture != null) [
          vkcapture
        ];
      };
    };
in
{
  flake.nixosModules.apps."obs-studio" = ObsStudioModule;
}
