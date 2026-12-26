# Needs /dev/kvm to run at speed, so CI only forces its drvPath. It starts no
# nested guests, so its driver also runs under plain emulation.
{
  config,
  metaOwner,
  nixosAppHelpers,
  ...
}:
let
  flakeModules = config.flake.nixosModules;
  libvirtApp = nixosAppHelpers.getApp "libvirt";
in
{
  perSystem =
    { pkgs, ... }:
    let
      request = "${pkgs.python3.interpreter} -I ${./_dhcp-request.py}";
      udhcpc = "${pkgs.busybox}/bin/udhcpc";
      udhcpcScript = pkgs.writeShellScript "udhcpc-script" ''
        case "$1" in
          deconfig) ${pkgs.iproute2}/bin/ip addr flush dev "$interface" ;;
          bound | renew) ${pkgs.iproute2}/bin/ip addr replace "$ip/$mask" dev "$interface" ;;
        esac
      '';
    in
    {
      checks.workloads-lease-limit = pkgs.testers.runNixOSTest {
        name = "workloads-lease-limit";

        nodes.machine =
          { lib, ... }:
          {
            imports = [
              libvirtApp
              flakeModules."workloads-networks"
              flakeModules."workloads-vms"
            ];

            # networks.nix turns WARP on for warp networks; this test declares none.
            options.programs.cloudflare-warp.extended.enable = lib.mkEnableOption "WARP";

            config = {
              _module.args = {
                hostName = "machine";
                inherit metaOwner;
              };
              networking.nftables.enable = true;
              programs.libvirt.extended.enable = true;
              users.users.${metaOwner.username} = {
                isNormalUser = true;
                uid = 1000;
              };
              workloads.networks.pool = {
                id = 6;
                egress = "none";
                isolatePeers = true;
                libvirt = {
                  enable = true;
                  uuid = "00000000-0000-4000-8000-0000000000bc";
                  # Three addresses, and the shortest lease libvirt accepts.
                  dhcp = {
                    start = 2;
                    end = 4;
                    leaseMinutes = 2;
                  };
                  bindLeases = true;
                };
              };
            };
          };

        testScript = ''
          import json
          import shlex
          from datetime import timedelta

          GATEWAY = "172.16.6.1"
          POOL = {"172.16.6.2", "172.16.6.3", "172.16.6.4"}
          MACS = {ns: f"52:54:00:00:00:0{ns}" for ns in "abc"}

          def leases():
              """Return the server's live leases as (MAC, address) to expiry."""
              now = int(machine.succeed("date +%s"))
              text = machine.succeed("cat /var/lib/libvirt/dnsmasq/vn-pool.status")
              return {
                  (lease["mac-address"], lease["ip-address"]): lease["expiry-time"]
                  for lease in json.loads(text or "[]")
                  if lease["expiry-time"] > now
              }

          def held(ns):
              return [address for mac, address in leases() if mac == MACS[ns]]

          def configured(ns):
              links = json.loads(machine.succeed(f"ip -n {ns} -j -4 addr show dev eth0"))
              return [entry["local"] for link in links for entry in link.get("addr_info", [])]

          def eventually(condition, seconds=60):
              with machine.nested("waiting for a condition"):
                  retry(lambda _: condition(), timeout=timedelta(seconds=seconds))

          def attach(ns):
              # Network namespaces stand in for guests.
              machine.succeed(
                  f"ip netns add {ns}",
                  f"ip link add {ns}-host type veth peer name eth0 netns {ns}",
                  f"ip link set {ns}-host master vn-pool up",
                  f"ip -n {ns} link set eth0 address {MACS[ns]} up",
              )
              machine.wait_until_succeeds(f"bridge link show dev {ns}-host | grep -q 'state forwarding'")

          def start_client(ns, client_id):
              machine.succeed(
                  f"systemd-run --collect --unit=dhcp-{ns} ip netns exec {ns}"
                  f" ${udhcpc} -f -i eth0 -t 30 -T 3 -x 0x3d:{client_id} -s ${udhcpcScript}"
              )
              eventually(lambda: len(held(ns)) == 1 and configured(ns) == held(ns))
              machine.wait_until_succeeds(f"ip netns exec {ns} ping -c 1 -W 2 {GATEWAY}")

          def request(ns, address, **fields):
              spec = {
                  "iface": "eth0",
                  "source": "0.0.0.0",
                  "chaddr": MACS[ns],
                  "address": address,
                  "server": GATEWAY,
              } | fields
              machine.succeed(f"ip netns exec {ns} ${request} {shlex.quote(json.dumps(spec))}")

          machine.wait_for_unit("multi-user.target")
          machine.wait_for_unit("workloads-vm-net-pool.service")

          with subtest("a guest gets and configures an address"):
              attach("a")
              start_client("a", "00aa")
              first = held("a")[0]
              assert first in POOL, first
              machine.succeed("systemctl stop dhcp-a.service")

          with subtest("new client identifiers move the one lease instead of adding one"):
              for index, address in enumerate([*sorted(POOL - {first}), first] * 2):
                  request("a", address, client_id=f"00bb{index:02x}", wait=True)
                  eventually(lambda: address in held("a"))
                  assert held("a") == [address], leases()

          with subtest("a port cannot ask for a lease as another client"):
              own = held("a")[0]
              machine.succeed(f"ip -n a addr replace {own}/24 dev eth0")
              free = sorted(POOL - {own})
              for source in ("0.0.0.0", own):
                  for index, fields in enumerate((
                      {"chaddr": "52:54:00:00:00:f0"},
                      {"htype": 6},
                      {"hlen": 5},
                      {"chaddr": "52:54:00:00:00:f1", "fragment": 16},
                  )):
                      request("a", free[index % 2], source=source, client_id="00cc", **fields)
              # The server answers in order, so this ACK follows every request above.
              # On a slow machine the port's own lease may have run out by now.
              before = leases().get((MACS["a"], own), 0)
              machine.succeed("sleep 2")
              request("a", own, wait=True)
              eventually(lambda: leases().get((MACS["a"], own), 0) > before)
              assert list(leases()) == [(MACS["a"], own)], leases()

          with subtest("a second guest starts while the first holds its lease"):
              attach("b")
              start_client("b", "00bb")
              assert len(leases()) == 2, leases()

          with subtest("a restarted guest gets its one lease back under a new identifier"):
              machine.succeed("ip -n a addr flush dev eth0")
              start_client("a", "00dd")
              assert held("a") == [own], leases()

          with subtest("both guests renew, also after the lease table reloads"):
              machine.succeed("systemctl restart workload-leases.service")
              machine.succeed("sleep 2")
              before = leases()
              for ns in "ab":
                  machine.succeed(f"systemctl kill --signal=USR1 dhcp-{ns}.service")
              eventually(lambda: all(leases()[key] > expiry for key, expiry in before.items()))
              assert leases().keys() == before.keys(), leases()

          with subtest("the lease of a removed guest expires while the other keeps its own"):
              kept = held("b")
              machine.succeed(
                  "systemctl kill --signal=KILL dhcp-a.service",
                  "ip link del a-host",
                  "ip netns del a",
              )
              assert held("a") == [own], leases()
              eventually(lambda: held("a") == [], seconds=180)
              assert held("b") == configured("b") == kept, leases()
              machine.succeed(f"ip netns exec b ping -c 1 -W 2 {GATEWAY}")
              eventually(
                  lambda: MACS["a"].replace(":", "")
                  not in machine.succeed("nft list table bridge workload-leases").replace(":", "")
              )

          with subtest("the freed capacity serves a new guest"):
              attach("c")
              start_client("c", "00ee")
              assert held("b") == configured("b") == kept, leases()
        '';
      };
    };
}
