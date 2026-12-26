# Codex puts an empty .git in each writable folder without one while a command runs,
# so that the command cannot create it. A killed run leaves the folder behind, and
# Claude's Remote Control cannot start a session in a folder with an empty .git.
#
# A write rule for .git would stop Codex from creating it, but the rule also grants
# the target of a symlink that a sandboxed command puts there.
{
  config,
  lib,
  metaOwner,
  ...
}:
let
  mountGateFor =
    config.flake.lib.nixos._localMirrorsMountGate
      or (throw "modules/git/mirror-root.nix no longer exports flake.lib.nixos._localMirrorsMountGate");
  inherit (config.flake.lib.agents) scratchDir;
in
{
  config.flake.nixosModules.hosts-common =
    {
      config,
      pkgs,
      utils,
      ...
    }:
    let
      ownerHome = config.users.users.${metaOwner.username}.home;
      # Writable for Codex and not repositories themselves. git also looks for a
      # .git in the parent folders, so /data counts for everything below it.
      folders = [
        "/data"
        "/data/projects"
        "/data/projects/igit"
        scratchDir
        "${ownerHome}/trees"
        "${ownerHome}/git"
        "${ownerHome}/igit"
        "${ownerHome}/.config"
      ];
      cleanup = pkgs.writeShellApplication {
        name = "codex-git-placeholder-cleanup";
        runtimeInputs = [
          pkgs.findutils
          pkgs.gnugrep
          pkgs.procps
        ];
        text = ''
          # A sandbox could start after the mount check and lose its .git, so wait
          # until no Codex runs.
          if pgrep -x codex >/dev/null; then exit 0; fi
          folders=(${lib.escapeShellArgs folders})
          for folder in "''${folders[@]}"; do
            placeholder="$folder/.git"
            [ -d "$placeholder" ] && [ ! -L "$placeholder" ] || continue
            # A running sandbox has it mounted read-only, and removing it would
            # let the command create a repository there.
            if grep -Fqs " $placeholder " /proc/[0-9]*/mountinfo; then continue; fi
            find "$placeholder" -maxdepth 0 -empty -mmin +1 -print -delete
          done
        '';
      };
      mountGate = mountGateFor scratchDir config.fileSystems utils;
    in
    {
      systemd = {
        services.codex-git-placeholder-cleanup = {
          description = "Remove empty .git folders left by killed Codex commands";
          inherit (mountGate) after unitConfig;
          serviceConfig = {
            Type = "oneshot";
            User = metaOwner.username;
            ExecStart = lib.getExe cleanup;
          };
        };
        timers.codex-git-placeholder-cleanup = {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = "*:0/15";
        };
      };
    };
}
