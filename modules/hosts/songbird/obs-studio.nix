_: {
  configurations.nixos.songbird.module = {
    # The iGPU drives no monitor, so recording encodes stay off the RTX 5080
    # that renders the game.
    programs.obs-studio.extended.intelEncodeDevice = "/dev/dri/by-path/pci-0000:00:02.0-render";
  };
}
