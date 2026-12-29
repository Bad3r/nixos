{ config, ... }:
let
  # IPv6 stays off by default because most workloads here do not need it. That
  # reduces kernel attack surface and removes a network path that could bypass
  # the VPN or expose a stable address.
  #
  # Two modes are supported when networking.enableIPv6 = false:
  #
  # 1. Full off (default, ipv6LoopbackOnly = false): sets ipv6.disable=1 on the
  #    kernel command line so the kernel does not register AF_INET6 at all,
  #    leaving no per-interface sysctl to turn back on.
  # 2. Loopback-only (ipv6LoopbackOnly = true): omits ipv6.disable=1 so local
  #    workloads can open AF_INET6 sockets and use ::1, while keeping
  #    net.ipv6.conf.{all,default}.disable_ipv6 = 1 and disabling RA/autoconf.
  #    Both sysctl and the inet nftables table are required because existing
  #    NetworkManager profiles with ipv6.method = auto re-enable
  #    disable_ipv6 = 0 on activated NICs.
  #
  # Revisit this when something needed requires off-box IPv6. Before turning
  # enableIPv6 back on, check that the firewall and the VPN cover IPv6.
  # Switching between full-off and loopback-only takes effect only after a
  # reboot. Activating a generation that lacks the ipv6-loopback-only table on a
  # kernel booted for loopback-only removes the block until then, so use
  # `nixos-rebuild boot` and reboot for that.
  body =
    { config, lib, ... }:
    {
      options.networking.ipv6LoopbackOnly = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Keep `AF_INET6` registered in the kernel so loopback (`::1`) works
          while keeping non-loopback IPv6 disabled via sysctl and blocked via
          an `inet` nftables table. Requires `networking.enableIPv6 = false`
          and `networking.nftables.enable = true`.
        '';
      };

      config = lib.mkMerge [
        {
          networking.enableIPv6 = lib.mkDefault false;
          boot.kernelParams =
            lib.mkIf (!config.networking.enableIPv6 && !config.networking.ipv6LoopbackOnly)
              [
                "ipv6.disable=1"
              ];
        }

        (lib.mkIf config.networking.ipv6LoopbackOnly {
          assertions = [
            {
              assertion = !config.networking.enableIPv6;
              message = "networking.ipv6LoopbackOnly cannot be enabled when networking.enableIPv6 is true.";
            }
            {
              assertion = config.networking.nftables.enable;
              message = "networking.ipv6LoopbackOnly requires networking.nftables.enable = true to block non-loopback IPv6.";
            }
          ];

          boot.kernel.sysctl = {
            # "lo" sorts after NixOS's "all" and "default" disable_ipv6 entries
            # in /etc/sysctl.d/60-nixos.conf, so loopback keeps ::1/128.
            "net.ipv6.conf.lo.disable_ipv6" = false;
            "net.ipv6.conf.all.accept_ra" = 0;
            "net.ipv6.conf.default.accept_ra" = 0;
            "net.ipv6.conf.all.autoconf" = 0;
            "net.ipv6.conf.default.autoconf" = 0;
          };
        })

        # Full-off hosts carry the table too, so a live switch away from
        # loopback-only keeps IPv6 blocked until the reboot applies
        # ipv6.disable=1.
        (lib.mkIf (!config.networking.enableIPv6 && config.networking.nftables.enable) {
          networking.nftables.tables.ipv6-loopback-only = {
            family = "inet";
            content = ''
              chain input {
                type filter hook input priority filter - 10; policy accept;
                iifname != "lo" meta nfproto ipv6 drop
              }

              chain forward {
                type filter hook forward priority filter - 10; policy accept;
                meta nfproto ipv6 drop
              }

              chain output {
                type filter hook output priority filter - 10; policy accept;
                oifname != "lo" meta l4proto ipv6-icmp drop
                oifname != "lo" meta nfproto ipv6 reject with icmpv6 admin-prohibited
              }
            '';
          };
        })
      ];
    };
in
{
  flake.nixosModules = {
    disable-ipv6 = body;
    hosts-common.imports = [ config.flake.nixosModules.disable-ipv6 ];
  };
}
