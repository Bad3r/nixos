_: {
  configurations.nixos.songbird.module = {
    programs.rip.extended.extraTrashPaths = [
      "/data/.Trash-1000"
      # Agents in sandboxes see /data/agents as a volume of its own.
      "/data/agents/.Trash-1000"
    ];
  };
}
