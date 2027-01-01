{
  configurations.nixos.songbird.module = {
    nix.settings = {
      max-jobs = "auto"; # 8P + 16E cores, 48 GB RAM
      max-substitution-jobs = 23; # nproc - 1 (24 threads)
      min-free = 53687091200; # 50GB - trigger GC when less than this
    };
    # Covers every build together, so a build that outgrows it fails instead of
    # taking memory from the desktop.
    systemd.services.nix-daemon.serviceConfig = {
      MemoryMax = "36G";
      MemorySwapMax = "8G";
    };
  };
}
