{ inputs, ... }:
let
  leasesModule =
    {
      config,
      lib,
      pkgs,
      utils,
      ...
    }:
    let
      libvirtNetworks = lib.filterAttrs (_: network: network.libvirt.enable) config.workloads.networks;
      networks = lib.filterAttrs (_: network: network.libvirt.bindLeases) libvirtNetworks;
      leaseDir = "/var/lib/libvirt/dnsmasq";

      declared = pkgs.writeText "workload-leases.json" (
        builtins.toJSON (
          lib.mapAttrsToList (name: network: {
            inherit name;
            inherit (network) bridge gateway subnet;
            # libvirt's lease helper rewrites it on every lease event.
            status = "${leaseDir}/${network.bridge}.status";
          }) networks
        )
      );

      # Serialized, since the watcher and a propagated reload may run it at once.
      refill = pkgs.writeShellApplication {
        name = "workload-leases-refill";
        runtimeInputs = [
          pkgs.nftables
          pkgs.util-linux
        ];
        text = ''
          exec flock /run/workload-leases.lock ${pkgs.python3.interpreter} -I ${./_leases.py} ${declared}
        '';
      };

      # Event-driven, with a periodic refill for an event that lands before the
      # watch exists or while a refill runs. The drain has a deadline, so a
      # guest churning its leases cannot starve the refill.
      watch = pkgs.writeShellApplication {
        name = "workload-leases-watch";
        runtimeInputs = [ pkgs.inotify-tools ];
        text = ''
          inotifywait -m -q -e close_write,moved_to --format %f \
            --include '(^|/)(${
              lib.concatMapStringsSep "|" (network: lib.escapeRegex network.bridge) (lib.attrValues networks)
            })\.status$' \
            ${leaseDir} | while :; do
            status=0
            read -r -t 30 _ || status=$?
            if [ "$status" -eq 0 ]; then
              for _ in 1 2 3 4 5; do
                read -r -t 0.2 _ || break
              done
            elif [ "$status" -le 128 ]; then
              exit 1
            fi
            # errexit would end the loop while inotifywait waits on.
            ${lib.getExe refill} || echo "workload-leases: refill failed; retrying" >&2
          done
        '';
      };

      linkLocalUnit = name: network: {
        name = "workload-linklocal-${name}";
        value =
          let
            device = "${utils.escapeSystemdPath "/sys/subsystem/net/devices/${network.bridge}"}.device";
          in
          {
            description = "Stop ${network.bridge} learning addresses from link-local frames";
            # Only the device unit pulls this in; workloads-linklocal-existing
            # handles bridges already present at switch without waiting 90 s on absent ones.
            wantedBy = [ device ];
            bindsTo = [ device ];
            after = [ device ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            # The bridge learns from link-local frames before any prerouting rule sees them.
            script = "echo 1 > /sys/class/net/${network.bridge}/bridge/no_linklocal_learn";
          };
      };

      existingLinkLocal = lib.optionalAttrs (libvirtNetworks != { }) {
        workloads-linklocal-existing = {
          description = "Apply link-local learning policy to already present workload bridges";
          wantedBy = [ "multi-user.target" ];
          serviceConfig.Type = "oneshot";
          script = lib.concatStrings (
            lib.mapAttrsToList (name: network: ''
              if [ -e /sys/class/net/${network.bridge}/bridge/no_linklocal_learn ]; then
                ${config.systemd.package}/bin/systemctl start --no-block workload-linklocal-${name}.service
              fi
            '') libvirtNetworks
          );
        };
      };

      # Guests attach only once the binding is loaded.
      networkUnit = name: _: {
        name = "workloads-vm-net-${name}";
        value = {
          requires = [ "workload-leases.service" ];
          after = [ "workload-leases.service" ];
        };
      };
    in
    {
      config = lib.mkMerge [
        # Pinned MACs mean nothing if a link-local frame can move them.
        { systemd.services = lib.mapAttrs' linkLocalUnit libvirtNetworks // existingLinkLocal; }

        # The table outlives the service, so dropping the last bindLeases
        # network deletes it instead of leaving its rules on the bridge.
        (lib.mkIf (networks == { } && libvirtNetworks != { }) {
          systemd.services.workload-leases = {
            description = "Remove the lease binding of workload bridges";
            wantedBy = [ "multi-user.target" ];
            after = [ "nftables.service" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = "${pkgs.nftables}/bin/nft destroy table bridge workload-leases";
            };
          };
        })

        (lib.mkIf (networks != { }) {
          # A pin lapses after an hour of silence, so with a longer lease a guest
          # could switch MACs and hold two.
          assertions = lib.mapAttrsToList (
            name: network:
            let
              minutes = network.libvirt.dhcp.leaseMinutes;
            in
            {
              assertion = minutes == null || minutes <= 60;
              message = "workloads.networks.${name}: bindLeases needs dhcp.leaseMinutes of at most 60";
            }
          ) networks;

          # A flushing reload would empty the port pins, and a guest could pin a peer's MAC before the refill.
          workloads.nftables.serviceTables = [ "bridge workload-leases" ];

          systemd.tmpfiles.settings.workload-leases.${leaseDir}.d = {
            mode = "0755";
            user = "root";
            group = "root";
          };

          # The service owns `bridge workload-leases`, so a ruleset reload
          # never empties its port pins.
          systemd.services = lib.mapAttrs' networkUnit networks // {
            workload-leases = {
              description = "Bind guests on workload bridges to their DHCP leases";
              wantedBy = [ "multi-user.target" ];
              requires = [ "nftables.service" ];
              after = [ "nftables.service" ];
              unitConfig.ReloadPropagatedFrom = [ "nftables.service" ];
              startLimitIntervalSec = 0;
              serviceConfig = {
                # Units ordered after this one then start with the table loaded.
                ExecStartPre = lib.getExe refill;
                ExecStart = lib.getExe watch;
                ExecReload = lib.getExe refill;
                Restart = "always";
                RestartSec = 1;
              };
            };
          };
        })
      ];
    };
in
{
  flake.nixosModules."workloads-vms" = leasesModule;

  perSystem =
    { pkgs, lib, ... }:
    let
      fixture = inputs.nixpkgs.lib.nixosSystem {
        modules = [
          leasesModule
          {
            options.workloads.networks = lib.mkOption { type = lib.types.attrs; };
            options.workloads.nftables.serviceTables = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            config = {
              nixpkgs.pkgs = pkgs;
              system.stateVersion = "26.05";
              workloads.networks.existing = {
                bridge = "vn-existing";
                libvirt = {
                  enable = true;
                  bindLeases = false;
                  autostart = false;
                };
              };
            };
          }
        ];
      };
      services = fixture.config.systemd.services;
      device = ''sys-subsystem-net-devices-vn\x2dexisting.device'';
      perBridge = services.workload-linklocal-existing;
      dispatcher = services.workloads-linklocal-existing;
    in
    {
      checks.workloads-linklocal =
        assert perBridge.wantedBy == [ device ];
        assert perBridge.bindsTo == [ device ];
        assert lib.hasInfix "/sys/class/net/vn-existing/bridge/no_linklocal_learn" perBridge.script;
        assert lib.elem "multi-user.target" dispatcher.wantedBy;
        assert lib.hasInfix "if [ -e /sys/class/net/vn-existing/bridge/no_linklocal_learn ]"
          dispatcher.script;
        assert lib.hasInfix "start --no-block workload-linklocal-existing.service" dispatcher.script;
        pkgs.runCommandLocal "workloads-linklocal" { } "touch $out";
    };
}
