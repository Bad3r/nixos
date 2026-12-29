# Answers DNS lookups of networking.blockedDomains with "no such name": a hook
# that systemd-resolved asks before it looks a name up, and a redirect for
# programs that would ask WARP's resolver themselves
# (docs/networking/blocked-domains-dns.md).
{ config, ... }:
let
  body =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.networking.blockedDomainsDns;
      name = "blocked-domains-dns";
      nft = lib.getExe pkgs.nftables;
      domains = pkgs.writeText "${name}.json" (builtins.toJSON config.networking.blockedDomains);
      # warp-svc puts its resolvers in /etc/resolv.conf. Login and Nix build users are
      # redirected: warp-svc, resolved, and the guest networks' DNS servers run
      # as system users and have to reach them.
      redirect = pkgs.writeText "${name}.nft" ''
        table inet ${name} {
          chain output {
            type nat hook output priority dstnat; policy accept;
            meta skuid 1000-59999 ip daddr { 127.0.2.2, 127.0.2.3 } meta l4proto { tcp, udp } th dport 53 dnat ip to 127.0.0.53
          }
        }
      '';
    in
    {
      options.networking.blockedDomainsDns.enable = lib.mkOption {
        type = lib.types.bool;
        default = config.networking.blockedDomains != [ ] && config.services.resolved.enable;
        defaultText = lib.literalExpression "config.networking.blockedDomains != [ ] && config.services.resolved.enable";
        description = ''
          Whether systemd-resolved answers that the names in
          `networking.blockedDomains` do not exist.
        '';
      };

      config = lib.mkIf cfg.enable {
        assertions = [
          {
            assertion = config.services.resolved.enable;
            message = "networking.blockedDomainsDns needs services.resolved.enable.";
          }
        ];

        systemd = {
          # resolved asks every socket in this directory, and carries on without
          # one that is gone.
          sockets.${name} = {
            description = "systemd-resolved hook for blocked domains";
            wantedBy = [ "sockets.target" ];
            listenStreams = [ "/run/systemd/resolve.hook/${name}" ];
            socketConfig = {
              SocketUser = "systemd-resolve";
              SocketMode = "0600";
              RemoveOnStop = true;
            };
          };

          services.${name} = {
            description = "Refuse DNS lookups of blocked domains";
            requires = [ "${name}.socket" ];
            # Up before the first lookup, which would otherwise wait for it to start.
            wantedBy = [ "multi-user.target" ];
            # A switch would otherwise close the socket for the whole activation.
            stopIfChanged = false;
            # Lookups wait in the socket while this restarts, so a script that
            # keeps failing gives up, which closes the socket.
            startLimitIntervalSec = 60;
            startLimitBurst = 5;
            serviceConfig = {
              ExecStart = "${lib.getExe pkgs.python3Minimal} -I ${./blocked-domains-dns.py} ${domains}";
              Restart = "on-failure";
              DynamicUser = true;
              CapabilityBoundingSet = "";
              LockPersonality = true;
              MemoryDenyWriteExecute = true;
              NoNewPrivileges = true;
              PrivateDevices = true;
              PrivateNetwork = true;
              ProtectClock = true;
              ProtectControlGroups = true;
              ProtectHome = true;
              ProtectHostname = true;
              ProtectKernelLogs = true;
              ProtectKernelModules = true;
              ProtectKernelTunables = true;
              ProtectSystem = "strict";
              RestrictAddressFamilies = "AF_UNIX";
              RestrictNamespaces = true;
              RestrictRealtime = true;
              SystemCallArchitectures = "native";
              SystemCallFilter = [
                "@system-service"
                "~@privileged"
              ];
            };
          };

          # Gone whenever resolved or the hook is, so those programs then reach
          # WARP's resolver as they would without this module.
          services."${name}-redirect" = {
            description = "Send user programs' WARP DNS lookups through systemd-resolved";
            bindsTo = [
              "systemd-resolved.service"
              "${name}.socket"
            ];
            after = [
              "nftables.service"
              "systemd-resolved.service"
              "${name}.socket"
            ];
            wantedBy = [
              "systemd-resolved.service"
              "${name}.socket"
            ];
            stopIfChanged = false;
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStartPre = "-${nft} delete table inet ${name}";
              ExecStart = "${nft} -f ${redirect}";
              ExecStopPost = "-${nft} delete table inet ${name}";
            };
          };
        };
      };
    };
in
{
  flake.nixosModules = {
    blocked-domains-dns = body;
    hosts-common.imports = [ config.flake.nixosModules.blocked-domains-dns ];
  };
}
