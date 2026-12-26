_:
let
  # IPv6 stays off because no workload here needs it. That reduces kernel attack
  # surface and removes a network path that could bypass the VPN or expose a
  # stable address.
  #
  # Both settings are needed. enableIPv6 = false tells NixOS modules to leave
  # IPv6 out of the configuration they generate, but in the kernel it only sets
  # the net.ipv6.conf.{all,default}.disable_ipv6 sysctls. NetworkManager writes
  # disable_ipv6 = 0 on each interface it activates with an IPv6 method such as
  # "auto". ipv6.disable=1 stops the kernel from registering AF_INET6, so there
  # is no per-interface setting to turn back on.
  #
  # Revisit this when something needed requires IPv6. Before turning it back on,
  # check that the firewall and the VPN cover IPv6. The change takes effect only
  # after a reboot.
  body =
    { config, lib, ... }:
    {
      networking.enableIPv6 = lib.mkDefault false;
      boot.kernelParams = lib.mkIf (!config.networking.enableIPv6) [ "ipv6.disable=1" ];
    };
in
{
  flake.nixosModules.hosts-common.imports = [ body ];
}
