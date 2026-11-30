_: {
  configurations.nixos.songbird.module = {
    # Encode on the RTX 5080 via NVENC: DP-4 is driven by it, avoiding
    # cross-GPU copies and Intel iHD VA-API rate-control shimmer.
    services.sunshine.extended = {
      autoUnpair = {
        enable = true;
        keepClients = [ "0xiPhone" ];
      };
      settings = {
        capture = "x11";
        encoder = "nvenc";
      };
    };
  };
}
