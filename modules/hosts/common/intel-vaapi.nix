_: {
  flake.nixosModules.hosts-common.imports = [
    (
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        options.gpu.intel.vaapi = {
          device = lib.mkOption {
            type = lib.types.nullOr (lib.types.strMatching "/dev/dri/.+");
            default = null;
            description = ''
              Intel render node for applications using VA-API. On an existing OBS
              installation, select Game-60fps-vaapi once from the Profile menu.
            '';
          };
          environment = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            readOnly = true;
            default = lib.optionalAttrs (config.gpu.intel.vaapi.device != null) {
              LIBVA_DRIVER_NAME = "iHD";
              LIBVA_DRIVERS_PATH = "${pkgs.intel-media-driver}/lib/dri";
            };
            defaultText = lib.literalMD "the Intel media driver environment when a render node is set, otherwise `{ }`";
            description = "Process environment for applications that use the Intel VA-API device.";
          };
        };
      }
    )
  ];
}
