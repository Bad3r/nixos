# NixOS VM test for networking.blockedDomainsDns. CI only forces its drvPath; run
# it with
#   nix build ".#checks.x86_64-linux.blocked-domains-dns"
{ config, ... }:
let
  inherit (config.flake) nixosModules;
in
{
  perSystem =
    { lib, pkgs, ... }:
    let
      answer = "203.0.113.7";
      # Stands in for WARP's resolver: any name has an address, and it logs what
      # it is asked.
      resolver = {
        systemd.services.warp-resolver = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig.ExecStart = lib.concatStringsSep " " [
            (lib.getExe pkgs.dnsmasq)
            "--keep-in-foreground --no-resolv --no-hosts --bind-interfaces"
            "--listen-address=127.0.2.2 --user=nobody --cache-size=0"
            "--log-queries --log-facility=/run/warp-queries"
            "--address=/#/${answer}"
          ];
        };
      };
    in
    {
      checks.blocked-domains-dns = pkgs.testers.runNixOSTest {
        name = "blocked-domains-dns";
        nodes.machine = {
          imports = [
            nixosModules.blocked-domains
            nixosModules.blocked-domains-dns
            resolver
          ];
          networking = {
            nftables.enable = true;
            nftables.flushRuleset = false;
            blockedDomains = [
              "vendor.test"
              "*-vendor.test"
            ];
          };
          services.resolved = {
            enable = true;
            settings.Resolve = {
              DNS = "127.0.2.2";
              Domains = "~.";
            };
          };
          specialisation.more.configuration.networking.blockedDomains = [ "extra.test" ];
          users.users.alice.isNormalUser = true;
          environment.systemPackages = [ pkgs.dnsutils ];
        };

        testScript = ''
          blocked = [
              "vendor.test",
              "o1.ingest.us.vendor.test",
              "browser-intake-us5-vendor.test",
              "UPPER.Vendor.test",
          ]
          # Names a looser match would catch.
          allowed = ["other.test", "notvendor.test", "vendor.test.other.test"]
          hook = "blocked-domains-dns"
          redirect = f"{hook}-redirect.service"
          answer = "${answer}"

          def dig(name, server, user="alice", flags=""):
              return machine.succeed(
                  f"runuser -u {user} -- dig +tries=1 +time=10 {flags} '{name}' @{server}"
              )

          def check_allowed(name):
              t.assertIn(answer, machine.succeed(f"getent ahostsv4 '{name}'"))

          def check_blocked(names=blocked[1:2], kinds=("A",)):
              machine.succeed("truncate -s0 /run/warp-queries")
              for name in names:
                  machine.fail(f"getent ahosts '{name}'")
                  for server in ["127.0.0.53", "127.0.2.2"]:
                      for flags in kinds:
                          t.assertIn("NXDOMAIN", dig(name, server, flags=flags), f"{name} {server} {flags}")
              t.assertNotIn("vendor.test", machine.succeed("cat /run/warp-queries").lower())

          # An emulated VM can take longer to start the script than a lookup waits.
          def wait_for_hook():
              machine.wait_until_succeeds("dig vendor.test @127.0.0.53 | grep NXDOMAIN")

          machine.wait_for_unit("multi-user.target")
          machine.wait_for_unit(redirect)
          wait_for_hook()

          with subtest("blocked names do not exist and never reach the resolver"):
              check_blocked(blocked, ("A", "AAAA", "HTTPS", "+tcp A", "+dnssec A"))

          with subtest("other names resolve"):
              for name in allowed:
                  check_allowed(name)
                  for server in ["127.0.0.53", "127.0.2.2"]:
                      t.assertIn(answer, dig(name, server))
                      t.assertIn(answer, dig(name, server, flags="+tcp"))

          with subtest("system users still reach WARP's resolver"):
              t.assertIn(answer, dig("vendor.test", "127.0.2.2", user="root"))

          with subtest("a killed hook comes back"):
              machine.succeed(f"systemctl kill -s KILL {hook}.service")
              wait_for_hook()
              check_blocked()
              check_allowed("other.test")

          with subtest("a killed resolver comes back with the redirect"):
              machine.succeed("systemctl kill -s KILL systemd-resolved.service")
              machine.wait_until_succeeds("getent ahostsv4 other.test")
              machine.wait_until_succeeds(f"systemctl is-active {redirect}")
              check_blocked()

          with subtest("restarting the resolver keeps the block"):
              machine.succeed("systemctl restart systemd-resolved.service")
              machine.wait_until_succeeds(f"systemctl is-active {redirect}")
              check_blocked()

          with subtest("reloading the firewall keeps the block"):
              machine.succeed("systemctl reload nftables.service")
              check_blocked()

          with subtest("with the resolver stopped, user programs reach WARP's resolver"):
              machine.succeed("systemctl stop systemd-resolved.service")
              t.assertIn(answer, dig("other.test", "127.0.2.2"))
              machine.succeed("systemctl start systemd-resolved.service")
              machine.wait_until_succeeds(f"systemctl is-active {redirect}")
              check_blocked()

          with subtest("a switch that changes the list keeps the socket open"):
              opened = f"systemctl show -P ActiveEnterTimestampMonotonic {hook}.socket"
              before = machine.succeed(opened)
              check_allowed("extra.test")
              machine.succeed("/run/current-system/specialisation/more/bin/switch-to-configuration test")
              wait_for_hook()
              check_blocked(["extra.test", "vendor.test"])
              t.assertEqual(before, machine.succeed(opened))

          with subtest("a hook that cannot run lets every name resolve"):
              machine.succeed(
                  f"mkdir -p /run/systemd/system/{hook}.service.d",
                  f"printf '[Service]\nExecStart=\nExecStart=/bin/false\n' > /run/systemd/system/{hook}.service.d/broken.conf",
                  "systemctl daemon-reload",
                  f"systemctl stop {hook}.service",
              )
              machine.execute("getent ahosts other.test")
              machine.wait_until_succeeds(f"systemctl is-failed {hook}.socket")
              check_allowed("other.test")
              check_allowed("vendor.test")
              t.assertIn(answer, dig("vendor.test", "127.0.2.2"))
              machine.succeed(
                  f"rm -r /run/systemd/system/{hook}.service.d",
                  "systemctl daemon-reload",
                  f"systemctl reset-failed {hook}.service {hook}.socket",
                  f"systemctl start {hook}.socket",
              )
              machine.wait_until_succeeds(f"systemctl is-active {redirect}")
              wait_for_hook()
              check_blocked()

          with subtest("the off switch"):
              machine.succeed(f"systemctl stop {hook}.socket")
              check_allowed("vendor.test")
              t.assertIn(answer, dig("vendor.test", "127.0.2.2"))
              machine.fail("nft list table inet blocked-domains-dns")
        '';
      };
    };
}
