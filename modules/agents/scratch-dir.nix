# The agent scratch root: sessions/<root session id> (each agent shell's TMPDIR),
# sessions/.harness (the agent processes' TMPDIR), and named topic dirs. Only
# sessions/ and the trash expire.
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
  harnessTmp = import ./_harness-tmp.nix scratchDir;
in
{
  options.flake.lib.agents.scratchDir = lib.mkOption {
    type = lib.types.str;
    readOnly = true;
    default = "/data/agents";
    description = "Agent scratch root: parent of the per-session shell TMPDIRs and the launchers' TMPDIR, and home of topic dirs.";
  };

  config.flake.nixosModules.hosts-common =
    {
      config,
      pkgs,
      utils,
      ...
    }:
    let
      owner = metaOwner.username;
      ownerHome = config.users.users.${owner}.home;
      sweep = pkgs.writeShellApplication {
        name = "agents-scratch-sweep";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.jq
          pkgs.gnugrep
          pkgs.procps
        ];
        text = ''
          scratch=${lib.escapeShellArg scratchDir}
          harness="${import ./_harness-tmp.nix "$scratch"}"
          owner_home=${lib.escapeShellArg ownerHome}

        ''
        + builtins.readFile ./_scratch-sweep.sh;
      };
      mountGate = mountGateFor scratchDir config.fileSystems utils;
    in
    {
      systemd = {
        # A mount-gated oneshot, not tmpfiles: /data is nofail, so tmpfiles would
        # create the directory on the root filesystem when the volume is absent.
        services.agents-scratch-dir = {
          description = "Provision the agent scratch directory";
          wantedBy = [ "multi-user.target" ];
          inherit (mountGate) unitConfig;
          # That unit gives a new volume to the owner.
          after = mountGate.after ++ [ "data-ownership.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = owner;
            Group = "users";
            ExecStart = [
              # Not as root: agents can replace the scratch root and what is inside
              # with a symlink, and install -d gives the target to the owner.
              (utils.escapeSystemdExecArgs [
                "${pkgs.coreutils}/bin/install"
                "-d"
                "-m"
                "0700"
                scratchDir
              ])
              (utils.escapeSystemdExecArgs [
                "${pkgs.coreutils}/bin/mkdir"
                "-p"
                harnessTmp
              ])
            ];
          };
        };

        # Session dirs and harness temp idle 7 days go to the trash. Except for the trash, nothing else in the scratch root expires; idle topic dirs only get logged.
        services.agents-scratch-sweep = {
          description = "Sweep idle agent session scratch";
          inherit (mountGate) after unitConfig;
          serviceConfig = {
            Type = "oneshot";
            User = owner;
            Group = "users";
            ExecStart = lib.getExe sweep;
            # The symlink checks run once, and a sandboxed agent could swap a folder
            # after them. A link must not lead to anything Codex cannot write itself.
            ProtectSystem = "strict";
            # "strict" leaves /home, /run/user and the two /dev folders writable.
            ProtectHome = "read-only";
            InaccessiblePaths = [
              "/dev/shm"
              "-/dev/mqueue"
            ];
            ReadWritePaths = [ "-${scratchDir}" ];
          };
        };
        timers.agents-scratch-sweep = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "daily";
            Persistent = true;
            RandomizedDelaySec = "1h";
          };
        };
      };
    };
}
