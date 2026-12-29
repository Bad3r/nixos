# NixOS VM test for networking.ipv6LoopbackOnly. CI only forces its drvPath;
# run it with
#   nix build ".#checks.x86_64-linux.ipv6-loopback-only"
{ config, ... }:
let
  inherit (config.flake) nixosModules;
in
{
  perSystem =
    { pkgs, ... }:
    let
      clientListener = pkgs.writeScript "ipv6-test-client-listener" ''
        #!${pkgs.python3}/bin/python3
        import pathlib
        import socket

        log = pathlib.Path("/run/client-v6-conns")
        log.write_text("0\n")
        srv = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        srv.bind(("fd00:db8::1", 18081))
        srv.listen(4)
        srv.settimeout(10.0)
        try:
            conn, _ = srv.accept()
            log.write_text("1\n")
            conn.close()
        except TimeoutError:
            pass
        finally:
            srv.close()
      '';

      peerServer = pkgs.writeScript "ipv6-test-peer-server" ''
        #!${pkgs.python3}/bin/python3
        import pathlib
        import socket
        import threading

        v6_log = pathlib.Path("/run/peer-v6-conns")
        v6_log.write_text("0\n")
        lock = threading.Lock()
        count = 0

        def make_v4_socket():
            sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind(("0.0.0.0", 18080))
            sock.listen(16)
            return sock

        def make_v6_socket():
            sock = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            sock.bind(("fd00:db8::2", 18080))
            sock.listen(16)
            return sock

        def serve_v4(sock):
            while True:
                conn, _ = sock.accept()
                conn.sendall(b"ok-v4\n")
                conn.close()

        def serve_v6(sock):
            global count
            while True:
                conn, _ = sock.accept()
                with lock:
                    count += 1
                    v6_log.write_text(f"{count}\n")
                conn.sendall(b"ok-v6\n")
                conn.close()

        # Bind both sockets before starting threads so a tentative-address
        # bind error exits the process and triggers systemd Restart=on-failure.
        s4 = make_v4_socket()
        s6 = make_v6_socket()
        t4 = threading.Thread(target=serve_v4, args=(s4,), daemon=True)
        t6 = threading.Thread(target=serve_v6, args=(s6,), daemon=True)
        t4.start()
        t6.start()
        t4.join()
        t6.join()
      '';
    in
    {
      checks.ipv6-loopback-only = pkgs.testers.runNixOSTest {
        name = "ipv6-loopback-only";

        nodes = {
          client = {
            imports = [ nixosModules.disable-ipv6 ];
            virtualisation.vlans = [ 1 ];
            networking = {
              nftables.enable = true;
              nftables.flushRuleset = false;
              ipv6LoopbackOnly = true;
            };
            environment.systemPackages = [ pkgs.python3 ];
          };

          peer = {
            virtualisation.vlans = [ 1 ];
            networking = {
              enableIPv6 = true;
              firewall.enable = false;
              interfaces.eth1.ipv6.addresses = [
                {
                  address = "fd00:db8::2";
                  prefixLength = 64;
                }
              ];
            };
            systemd.services.ipv6-test-peer = {
              wantedBy = [ "multi-user.target" ];
              after = [ "network-online.target" ];
              wants = [ "network-online.target" ];
              serviceConfig = {
                ExecStart = peerServer;
                Restart = "on-failure";
                RestartSec = "1s";
              };
            };
            environment.systemPackages = [ pkgs.python3 ];
          };
        };

        testScript = ''
          start_all()
          client.wait_for_unit("multi-user.target")
          peer.wait_for_unit("multi-user.target")
          peer.wait_until_succeeds("ip -6 addr show dev eth1 | grep -q 'fd00:db8::2/64' && ! ip -6 addr show dev eth1 | grep -q tentative")
          peer.wait_for_unit("ipv6-test-peer.service")
          # Check listening sockets via ss instead of connecting so the peer server
          # remains the sole writer to /run/peer-v6-conns.
          peer.wait_until_succeeds("ss -ltn | grep -q '0.0.0.0:18080'")
          peer.wait_until_succeeds("ss -ltn | grep -q '\\[fd00:db8::2\\]:18080'")

          with subtest("kernel command line omits ipv6.disable=1 and AF_INET6 is registered"):
              cmdline = client.succeed("cat /proc/cmdline")
              t.assertNotIn("ipv6.disable=1", cmdline)
              client.succeed("python3 -c 'import socket; s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM, 0); s.close()'")

          with subtest("sysctl defaults keep loopback enabled and disable non-loopback IPv6"):
              checks = {
                  "net.ipv6.conf.lo.disable_ipv6": "0",
                  "net.ipv6.conf.all.disable_ipv6": "1",
                  "net.ipv6.conf.default.disable_ipv6": "1",
                  "net.ipv6.conf.eth1.disable_ipv6": "1",
                  "net.ipv6.conf.all.accept_ra": "0",
                  "net.ipv6.conf.default.accept_ra": "0",
                  "net.ipv6.conf.all.autoconf": "0",
                  "net.ipv6.conf.default.autoconf": "0",
              }
              for key, expected in checks.items():
                  actual = client.succeed(f"sysctl -n {key}").strip()
                  t.assertEqual(actual, expected, f"{key}: expected {expected}, got {actual}")

          with subtest("loopback has ::1/128 and supports TCP and UDP round-trips"):
              lo_addr = client.succeed("ip -6 addr show dev lo")
              t.assertIn("::1/128", lo_addr)
              client.succeed("""python3 - <<'EOF'
          import socket
          import threading

          # UDP round-trip over ::1
          u_srv = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
          u_srv.settimeout(2.0)
          u_srv.bind(("::1", 0))
          u_port = u_srv.getsockname()[1]
          u_cli = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
          u_cli.settimeout(2.0)
          u_cli.sendto(b"ping6", ("::1", u_port))
          data, addr = u_srv.recvfrom(64)
          assert data == b"ping6", data
          u_srv.sendto(b"pong6", addr)
          reply, _ = u_cli.recvfrom(64)
          assert reply == b"pong6", reply
          u_cli.close()
          u_srv.close()

          # TCP round-trip over ::1
          t_srv = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
          t_srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
          t_srv.bind(("::1", 0))
          t_srv.listen(1)
          t_port = t_srv.getsockname()[1]
          received = []

          def accept_one():
              conn, _ = t_srv.accept()
              received.append(conn.recv(64))
              conn.sendall(b"tcp-ok")
              conn.close()

          th = threading.Thread(target=accept_one, daemon=True)
          th.start()
          t_cli = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
          t_cli.settimeout(2.0)
          t_cli.connect(("::1", t_port))
          t_cli.sendall(b"hello6")
          resp = t_cli.recv(64)
          t_cli.close()
          th.join(timeout=2.0)
          t_srv.close()
          assert received == [b"hello6"], received
          assert resp == b"tcp-ok", resp
          EOF""")

          with subtest("nftables table contains expected input, forward, and output rules"):
              input_chain = client.succeed("nft list chain inet ipv6-loopback-only input")
              t.assertIn("type filter hook input priority filter - 10; policy accept;", input_chain)
              t.assertIn('iifname != "lo" meta nfproto ipv6 drop', input_chain)

              forward_chain = client.succeed("nft list chain inet ipv6-loopback-only forward")
              t.assertIn("type filter hook forward priority filter - 10; policy accept;", forward_chain)
              t.assertIn("meta nfproto ipv6 drop", forward_chain)

              output_chain = client.succeed("nft list chain inet ipv6-loopback-only output")
              t.assertIn("type filter hook output priority filter - 10; policy accept;", output_chain)
              t.assertIn('oifname != "lo" meta l4proto ipv6-icmp drop', output_chain)
              # nftables drops the redundant "meta nfproto ipv6" match when listing a rule that rejects with icmpv6.
              t.assertIn('oifname != "lo" reject with icmpv6 admin-prohibited', output_chain)

          with subtest("off-box IPv6 stays blocked even after NIC re-enables disable_ipv6=0"):
              # Simulate NetworkManager activating eth1 with ipv6.method = auto.
              client.succeed(
                  "sysctl -w net.ipv6.conf.eth1.disable_ipv6=0",
                  "ip -6 addr add fd00:db8::1/64 dev eth1 nodad",
              )

              def snmp6_counter(node, name):
                  out = node.succeed("cat /proc/net/snmp6")
                  for line in out.splitlines():
                      parts = line.split()
                      if len(parts) == 2 and parts[0] == name:
                          return int(parts[1])
                  return 0

              echo_before = snmp6_counter(peer, "Icmp6InEchos")

              # Confirm the kernel routes the peer over eth1 so ENETUNREACH cannot masquerade as a reject.
              route = client.succeed("ip -6 route get fd00:db8::2")
              t.assertIn("dev eth1", route)

              # Outgoing IPv6 TCP fails quickly with EACCES from ICMPv6 admin-prohibited.
              out = client.succeed("""python3 - <<'EOF'
          import errno
          import socket
          import time

          sock = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
          sock.settimeout(5.0)
          start = time.monotonic()
          try:
              sock.connect(("fd00:db8::2", 18080))
              raise AssertionError("expected outgoing IPv6 TCP connect to fail")
          except TimeoutError as exc:
              raise AssertionError(f"expected immediate reject, got timeout: {exc}")
          except OSError as exc:
              elapsed = time.monotonic() - start
              print(f"outgoing IPv6 TCP failed in {elapsed:.3f}s: {exc!r}")
              assert exc.errno == errno.EACCES, f"expected EACCES from admin-prohibited reject, got {exc!r}"
              assert elapsed < 2.0, f"expected immediate reject (<2s), took {elapsed:.2f}s ({exc})"
          finally:
              sock.close()
          EOF""")
              print(f"CLIENT_TCP_CHECK: {out.strip()}")
              t.assertEqual(peer.succeed("cat /run/peer-v6-conns").strip(), "0")

              # Outgoing ICMPv6 is silently dropped and never reaches peer.
              client.fail("ping -6 -c 1 -W 1 fd00:db8::2")
              echo_after = snmp6_counter(peer, "Icmp6InEchos")
              t.assertEqual(echo_after, echo_before, f"peer received ICMPv6 echoes: {echo_before} -> {echo_after}")

              # Incoming IPv6 TCP from peer to client is dropped by the input chain.
              # Install a static neighbor on peer and a probe counter at the head of
              # client's input chain so blocked egress cannot mask an untested ingress path.
              client_mac = client.succeed("cat /sys/class/net/eth1/address").strip()
              peer.succeed(f"ip -6 neigh replace fd00:db8::1 lladdr {client_mac} dev eth1 nud permanent")
              client.succeed('nft insert rule inet ipv6-loopback-only input iifname != "lo" meta nfproto ipv6 counter comment "test-input-drop-probe"')
              # Hooked between the table under test and nixos-fw, so it sees only what the drop rule lets through.
              client.succeed("nft 'table inet test-after-drop { chain input { type filter hook input priority filter - 5; policy accept; iifname != \"lo\" meta nfproto ipv6 counter comment \"test-after-drop-probe\"; }; }'")
              client.succeed("${clientListener} >/dev/null 2>&1 &")
              client.wait_until_succeeds("ss -ltn | grep -q '\\[fd00:db8::1\\]:18081'")
              peer.succeed("""python3 - <<'EOF'
          import socket

          sock = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
          sock.settimeout(1.5)
          try:
              sock.connect(("fd00:db8::1", 18081))
              raise AssertionError("expected incoming IPv6 TCP connect to fail")
          except OSError as exc:
              print(f"incoming IPv6 TCP failed: {exc!r}")
          finally:
              sock.close()
          EOF""")
              import re
              input_after = client.succeed("nft list chain inet ipv6-loopback-only input")
              m = re.search(r"packets (\d+) bytes \d+ comment \"test-input-drop-probe\"", input_after)
              assert m is not None, f"missing probe counter in input chain:\n{input_after}"
              t.assertGreaterEqual(int(m.group(1)), 1, f"expected input probe packet to hit client input chain:\n{input_after}")
              after_drop = client.succeed("nft list chain inet test-after-drop input")
              m = re.search(r"packets (\d+) bytes \d+ comment \"test-after-drop-probe\"", after_drop)
              assert m is not None, f"missing counter after the drop rule:\n{after_drop}"
              t.assertEqual(int(m.group(1)), 0, f"IPv6 packets passed the drop rule:\n{after_drop}")
              t.assertEqual(client.succeed("cat /run/client-v6-conns").strip(), "0")

              # IPv4 connectivity remains working.
              resp = client.succeed("""python3 - <<'EOF'
          import socket

          with socket.create_connection(("192.168.1.2", 18080), timeout=5.0) as s:
              print(s.recv(64).decode().strip())
          EOF""").strip()
              t.assertEqual(resp, "ok-v4")
        '';
      };
    };
}
