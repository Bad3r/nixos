_: {
  configurations.nixos.songbird.module =
    { config, ... }:
    {
      # Sandboxed agents can replace both directories: a session can run in
      # /data, and /data/agents is a volume of its own to them.
      programs.rip.extended.extraTrash = {
        data = {
          path = "/data/.Trash-1000";
          writablePath = "/data";
        };
        agents = {
          path = "/data/agents/.Trash-1000";
          writablePath = "/data/agents";
        };
      };

      # Codex cannot write to the mirrors, so a link must not lead there.
      systemd.services.rip-expire-trash-data.serviceConfig.ReadOnlyPaths = [
        "-${config.localMirrors.root}"
      ];
    };
}
