/*
  Package: obs-studio
  Description: Free and open source software for video recording and live streaming.
  Homepage: https://obsproject.com/
  Documentation: https://obsproject.com/kb/
  Repository: https://github.com/obsproject/obs-studio

  Summary:
    * Records the screen or a single game window to a file, hardware-encoded through NVENC, or through VA-API on an Intel GPU named by intelEncodeDevice.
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
      base = pkgs.wrapOBS.override { obs-studio = cfg.package; } { inherit (cfg) plugins; };
      wrapped =
        if cfg.intelEncodeDevice == null then
          base
        else
          pkgs.symlinkJoin {
            inherit (base) name meta passthru;
            paths = [ base ];
            nativeBuildInputs = [ pkgs.makeWrapper ];
            postBuild = ''
              wrapProgram $out/bin/obs \
                --set LIBVA_DRIVER_NAME iHD \
                --set LIBVA_DRIVERS_PATH "${pkgs.intel-media-driver}/lib/dri"
            '';
          };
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

        intelEncodeDevice = lib.mkOption {
          type = lib.types.nullOr (lib.types.strMatching "/dev/dri/.+");
          default = null;
          example = "/dev/dri/by-path/pci-0000:00:02.0-render";
          description = ''
            Render node of an Intel GPU that encodes recordings through VA-API
            and intel-media-driver, whatever LIBVA_DRIVER_NAME the session sets.
            The seeded profile then records with the FFmpeg VA-API encoder on
            this node. Null seeds NVENC.
          '';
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
