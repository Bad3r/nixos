_: {
  configurations.nixos.songbird.module =
    { config, lib, ... }:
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
      systemd.services =
        lib.genAttrs
          [
            "rip-expire-trash-data"
            "rip-expire-trash-agents"
          ]
          (_: {
            serviceConfig.InaccessiblePaths = [ "-${config.localMirrors.root}" ];
          });
    };
}
