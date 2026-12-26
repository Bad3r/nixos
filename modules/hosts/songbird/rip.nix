_: {
  configurations.nixos.songbird.module = {
    programs.rip.extended.extraTrash = {
      data.path = "/data/.Trash-1000";
      # Agents in sandboxes see /data/agents as a volume of its own, and can
      # replace this directory.
      agents = {
        path = "/data/agents/.Trash-1000";
        writablePath = "/data/agents";
      };
    };
  };
}
