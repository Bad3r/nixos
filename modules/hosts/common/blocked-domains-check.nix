# NixOS VM tests for networking.blockedDomains. CI only forces their drvPaths;
# run them with
#   nix build ".#checks.x86_64-linux.blocked-domains" ".#checks.x86_64-linux.blocked-domains-browsers"
{ config, ... }:
let
  inherit (config.flake) nixosModules;
in
{
  perSystem =
    { lib, pkgs, ... }:
    let
      blockedDomains = [
        "vendor.test"
        "*-vendor.test"
      ];
      blocked = [
        "vendor.test"
        "o1.ingest.us.vendor.test"
        "browser-intake-us5-vendor.test"
        "UPPER.Vendor.test"
      ];
      # Names a looser match would catch.
      allowed = [
        "other.test"
        "notvendor.test"
        "vendor.test.other.test"
      ];

      # A public address: the block skips private ones, the VM test network included.
      serverIp = "203.0.113.1";
      clientIp = "203.0.113.2";

      # A page at /allowed or /blocked that opens this many names in that group.
      pageSize = 100;
      manyNames = domain: lib.genList (n: "n${toString n}.many.${domain}") pageSize;
      pageHosts = [
        "page.other.test"
        "done.other.test"
      ]
      ++ manyNames "other.test"
      ++ manyNames "vendor.test";
      page =
        domain:
        pkgs.writeText "page.html" ''
          <script>
            const get = (host) => fetch("https://" + host + "/", { mode: "no-cors" });
            Promise.allSettled(${builtins.toJSON (manyNames domain)}.map(get)).then(() => get("done.other.test"));
          </script>
        '';

      cert = pkgs.runCommandLocal "blocked-domains-cert" { nativeBuildInputs = [ pkgs.openssl ]; } ''
        mkdir "$out"
        key=(-newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650)
        openssl req -x509 "''${key[@]}" -subj "/CN=test CA" -keyout ca.key -out "$out/ca.pem"
        openssl req -x509 "''${key[@]}" -subj /CN=test -CA "$out/ca.pem" -CAkey ca.key \
          -addext basicConstraints=critical,CA:FALSE \
          -addext "subjectAltName=${
            lib.concatMapStringsSep "," (name: "DNS:${name}") (
              blocked
              ++ allowed
              ++ [
                "*.other.test"
                "*.many.other.test"
                "*.many.vendor.test"
              ]
            )
          }" \
          -keyout "$out/key.pem" -out "$out/cert.pem"
        openssl x509 -in "$out/cert.pem" -pubkey -noout | openssl pkey -pubin -outform der \
          | openssl dgst -sha256 -binary | openssl base64 -A > "$out/spki"
      '';

      address = ip: {
        networking.interfaces.eth1.ipv4.addresses = [
          {
            address = ip;
            prefixLength = 24;
          }
        ];
      };

      # Logs every request that arrives, which is what a block must prevent.
      server = {
        imports = [ (address serverIp) ];
        networking.firewall.enable = false;
        boot.kernelModules = [ "ip_gre" ];
        services.nginx = {
          enable = true;
          commonHttpConfig = ''
            log_format names '$server_protocol $host';
            access_log /var/log/nginx/names.log names;
          '';
          virtualHosts.default = {
            default = true;
            addSSL = true;
            quic = true;
            reuseport = true;
            http3 = true;
            sslCertificate = "${cert}/cert.pem";
            sslCertificateKey = "${cert}/key.pem";
            locations = {
              "/" = {
                return = "200 'reached\n'";
                extraConfig = "default_type text/html;";
              };
              "= /allowed" = {
                alias = page "other.test";
                extraConfig = "default_type text/html;";
              };
              "= /blocked" = {
                alias = page "vendor.test";
                extraConfig = "default_type text/html;";
              };
              "/bulk".root = pkgs.runCommandLocal "blocked-domains-bulk" { } ''
                mkdir "$out"
                head -c 200M /dev/zero > "$out/bulk"
              '';
            };
          };
        };
        # Answers each line, on a public and a private address.
        systemd.services.echo = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig.ExecStart = "${lib.getExe pkgs.socat} TCP-LISTEN:7000,fork,reuseaddr EXEC:${pkgs.coreutils}/bin/cat";
        };
      };

      client = {
        imports = [
          nixosModules.blocked-domains
          (address clientIp)
        ];
        networking = {
          nftables.enable = true;
          nftables.flushRuleset = false;
          inherit blockedDomains;
        };
      };
    in
    {
      checks.blocked-domains = pkgs.testers.runNixOSTest {
        name = "blocked-domains";
        nodes = {
          inherit server;
          client = {
            imports = [ client ];
            boot.kernelModules = [ "ip_gre" ];
            boot.kernel.sysctl."net.ipv4.conf.all.forwarding" = true;
            networking.firewall.checkReversePath = "loose";
            environment.systemPackages = [
              pkgs.socat
              pkgs.openssl
            ];
          };
        };

        testScript = ''
          import json
          import time

          blocked = json.loads('${builtins.toJSON blocked}')
          allowed = json.loads('${builtins.toJSON allowed}')
          public = "${serverIp}"
          tunnel = "198.51.100.1"

          # --resolve skips DNS, as a program with its own encrypted DNS does.
          def curl(name, ip=public, scheme="https", flags="", path="/", prefix=""):
              port = 443 if scheme == "https" else 80
              return (
                  f"{prefix} curl -sSk --max-time 8 {flags} --resolve '{name}:{port}:{ip}' '{scheme}://{name}{path}'"
              )

          def names():
              return server.succeed("cat /var/log/nginx/names.log")

          def check_paths(label, **where):
              for kind, options in {
                  "HTTP/1.1": {"flags": "--http1.1"},
                  "HTTP/2.0": {"flags": "--http2"},
                  "HTTP/3.0": {"flags": "--http3-only"},
                  "plain HTTP": {"scheme": "http"},
              }.items():
                  with subtest(f"{label}, {kind}"):
                      server.succeed("truncate -s 0 /var/log/nginx/names.log")
                      for name in allowed:
                          assert "reached" in client.succeed(curl(name, **options, **where)), name
                      seen = names()
                      for name in allowed:
                          assert name in seen, f"{name} is missing from {seen}"
                      if kind.startswith("HTTP/"):
                          assert all(line.startswith(kind) for line in seen.splitlines()), seen
                      server.succeed("truncate -s 0 /var/log/nginx/names.log")
                      for name in blocked:
                          start = time.monotonic()
                          status, output = client.execute(curl(name, **options, **where) + " 2>&1")
                          elapsed = time.monotonic() - start
                          print(f"{label} {kind} {name}: exit {status} after {elapsed:.1f} s: {output}")
                          assert status not in (0, 28), f"{name} did not fail at once: {status} {output}"
                      assert names() == "", f"a blocked request arrived: {names()}"

          start_all()
          server.wait_for_unit("nginx.service")
          server.wait_for_unit("echo.service")
          client.wait_for_unit("multi-user.target")
          client.wait_for_unit("blocked-domains.service")
          client.succeed(f"ping -c 1 {public}")

          check_paths("direct")

          with subtest("a ClientHello in small pieces is still read"):
              client.succeed("ip link set eth1 mtu 576")
              assert "reached" in client.succeed(curl("other.test"))
              status, output = client.execute(curl("vendor.test") + " 2>&1")
              assert status not in (0, 28), f"{status} {output}"
              client.succeed("ip link set eth1 mtu 1500")

          with subtest("the block is logged with its name"):
              client.succeed("journalctl -t blocked-domains | grep -F 'blocked domain vendor.test'")

          # The policy routing warp-svc installs: everything it did not send
          # itself enters the tunnel.
          with subtest("tunnel setup"):
              for machine, here, there, inner in (
                  (server, "${serverIp}", "${clientIp}", "198.51.100.1"),
                  (client, "${clientIp}", "${serverIp}", "198.51.100.2"),
              ):
                  machine.succeed(
                      f"ip tunnel add CloudflareWARP mode gre local {here} remote {there}",
                      f"ip addr add {inner}/24 dev CloudflareWARP",
                      "ip link set CloudflareWARP up",
                  )
              client.succeed(
                  "ip route add 198.51.100.0/24 dev CloudflareWARP table 65743",
                  "ip rule add not fwmark 0x100cf lookup 65743",
              )
              client.succeed("ip route del 198.51.100.0/24 dev CloudflareWARP table main")
          check_paths("through the tunnel", ip=tunnel)

          with subtest("bridged guest setup"):
              client.succeed(
                  "ip link add vn-guest type bridge",
                  "ip addr add 172.16.1.1/24 dev vn-guest",
                  "ip link set vn-guest up",
                  "ip netns add guest",
                  "ip link add guest0 type veth peer name eth0 netns guest",
                  "ip link set guest0 master vn-guest up",
                  "ip -n guest addr add 172.16.1.10/24 dev eth0",
                  "ip -n guest link set eth0 up",
                  "ip -n guest route add default via 172.16.1.1",
              )
              server.succeed("ip route add 172.16.1.0/24 via ${clientIp}")
          check_paths("bridged guest", prefix="ip netns exec guest")

          with subtest("a finished handshake leaves the queue"):
              def queued():
                  return int(client.succeed("awk '$1 == 61 { print $8 }' /proc/net/netfilter/nfnetlink_queue"))
              before = queued()
              out = client.succeed(curl("other.test", path="/bulk", flags="--max-time 60 -o /dev/null -w '%{size_download} %{speed_download}'"))
              print(f"bulk over TLS: {out}, {queued() - before} packets queued")
              assert out.startswith("209715200 "), out
              assert queued() - before < 2000, f"{queued() - before} packets queued"
              before = queued()
              out = client.succeed(curl("other.test", path="/bulk", flags="--http3-only --max-time 60 -o /dev/null -w '%{size_download} %{speed_download}'"))
              print(f"bulk over QUIC: {out}, {queued() - before} packets queued")
              assert out.startswith("209715200 "), out
              assert queued() - before < 2000, f"{queued() - before} packets queued"

          with subtest("UDP on port 443 that is not QUIC still flows"):
              server.succeed("systemctl stop nginx.service")
              server.succeed("systemd-run --unit iperf ${lib.getExe pkgs.iperf3} -s -p 443")
              server.wait_for_open_port(443)
              before = queued()
              report = json.loads(client.succeed(f"${lib.getExe pkgs.iperf3} -c {public} -p 443 -u -b 300M -l 1200 -t 5 -J"))
              end = report["end"]["sum"]
              print(f"UDP/443: {end['bits_per_second'] / 1e6:.0f} Mbit/s, {end['lost_percent']:.2f}% lost, {queued() - before} packets queued")
              assert end["lost_percent"] < 5, end
              server.succeed("systemctl stop iperf.service && systemctl start nginx.service")

          def hold(name, ip):
              client.succeed(
                  f"mkfifo /tmp/{name}.in",
                  f"systemd-run --unit hold-{name} --setenv=PATH=$PATH sh -c 'exec 3<>/tmp/{name}.in; socat - TCP:{ip}:7000 <&3 >/tmp/{name}.out'",
              )

          def say(name, word):
              client.succeed(f"echo {word} > /tmp/{name}.in")

          def heard(name, word):
              client.wait_until_succeeds(f"grep -q {word} /tmp/{name}.out", timeout=20)

          private = server.succeed("ip -4 -o addr show eth1 | grep -o '192[.]168[.][0-9.]*' | head -1").strip()

          with subtest("a live unfinished connection survives restarts and a crash"):
              hold("public", public)
              hold("private", private)
              for name in ("public", "private"):
                  say(name, "before")
                  heard(name, "before")
              client.succeed("systemctl restart blocked-domains.service")
              say("public", "restarted")
              heard("public", "restarted")
              client.succeed("systemctl kill --signal=KILL blocked-domains.service")
              say("public", "killed")
              heard("public", "killed")
              client.wait_for_unit("blocked-domains.service")
              assert "reached" in client.wait_until_succeeds(curl("other.test"), timeout=20)
              client.fail(curl("vendor.test"))

          with subtest("reloading the firewall keeps the block"):
              client.succeed("systemctl reload nftables.service")
              assert "reached" in client.succeed(curl("other.test"))
              client.fail(curl("vendor.test"))

          with subtest("nothing public passes while Suricata is stopped, private addresses do"):
              client.succeed("systemctl stop blocked-domains.service")
              server.succeed("truncate -s 0 /var/log/nginx/names.log")
              client.fail(curl("vendor.test"))
              client.fail(curl("other.test"))
              assert names() == "", names()
              say("private", "stopped")
              heard("private", "stopped")
              assert "reached" in client.succeed(curl("other.test", ip=private))
              # SOL_SOCKET, SO_MARK, and the mark warp-svc sets on the tunnel's own packets.
              echoed = "echo tunnel | timeout 5 socat -t 2 - TCP:${serverIp}:7000"
              assert "tunnel" in client.succeed(f"{echoed},setsockopt-socket=1:36:i65743")
              client.fail(echoed)
              say("public", "queued")
              client.succeed("systemctl start blocked-domains.service")
              assert "reached" in client.wait_until_succeeds(curl("other.test"), timeout=20)
              heard("public", "queued")
        '';
      };

      # Browsers split their QUIC handshake, which curl does not, and differently
      # on each connection, so one page opens many names.
      checks.blocked-domains-browsers = pkgs.testers.runNixOSTest {
        name = "blocked-domains-browsers";
        nodes = {
          inherit server;
          client = {
            imports = [ client ];
            virtualisation.memorySize = 3072;
            virtualisation.cores = 4;
            networking.hosts.${serverIp} = pageHosts;
            environment.systemPackages = [ pkgs.chromium ];
            programs.firefox = {
              enable = true;
              policies.Certificates.Install = [ "${cert}/ca.pem" ];
              autoConfig = lib.concatLines (
                lib.mapAttrsToList (name: value: "lockPref(${builtins.toJSON name}, ${builtins.toJSON value});") {
                  "browser.shell.checkDefaultBrowser" = false;
                  "datareporting.policy.dataSubmissionEnabled" = false;
                  "network.captive-portal-service.enabled" = false;
                  "network.connectivity-service.enabled" = false;
                  "network.http.http3.disable_when_third_party_roots_found" = false;
                  "network.http.http3.alt-svc-mapping-for-testing" = lib.concatMapStringsSep "," (
                    name: "${name};h3=:443"
                  ) pageHosts;
                }
              );
            };
          };
        };

        testScript = ''
          from datetime import timedelta

          spki = open("${cert}/spki").read()
          flags = f"--ignore-certificate-errors-spki-list={spki} --host-resolver-rules='MAP * ${serverIp}'"
          chromium = f"chromium --headless --no-sandbox --disable-gpu --user-data-dir=/tmp/profile {flags}"
          browsers = {
              "chromium-quic": f"{chromium} --origin-to-force-quic-on='*'",
              "chromium-tcp": f"{chromium} --disable-quic",
              "firefox-quic": "firefox --headless --no-remote --profile /tmp/profile",
          }

          def visit(browser, group):
              """Opens the page and returns the lines the server logged for the group's names."""
              server.succeed("truncate -s 0 /var/log/nginx/names.log")
              client.succeed(
                  "rm -rf /tmp/profile; mkdir /tmp/profile",
                  f"systemd-run --unit browser --setenv=HOME=/tmp/profile --setenv=PATH=$PATH sh -c \"exec {browsers[browser]} https://page.other.test/{group}\"",
              )
              try:
                  server.wait_until_succeeds("grep -q ' done.other.test' /var/log/nginx/names.log", timeout=timedelta(seconds=90))
              finally:
                  print(client.succeed("journalctl -u browser --no-pager | tail -5"))
                  client.succeed("systemctl stop browser || true")
              return [
                  line
                  for line in server.succeed("cat /var/log/nginx/names.log").splitlines()
                  if ".many." in line
              ]

          def refused(protocol):
              return int(client.succeed(
                  f"journalctl -t blocked-domains -o cat | grep 'blocked domain vendor.test' | grep '\"proto\":\"{protocol}\"'"
                  " | grep -oE 'n[0-9]+[.]many[.]vendor[.]test' | sort -u | wc -l"
              ))

          start_all()
          server.wait_for_unit("nginx.service")
          client.wait_for_unit("blocked-domains.service")
          client.succeed("ping -c 1 ${serverIp}")

          for browser in browsers:
              protocol = "TCP" if browser == "chromium-tcp" else "UDP"
              version = "HTTP/2.0" if protocol == "TCP" else "HTTP/3.0"
              with subtest(f"{browser} opens every allowed name"):
                  seen = visit(browser, "allowed")
                  over = sum(line.startswith(version) for line in seen)
                  print(f"{browser}: {len(seen)} allowed names arrived, {over} over {version}")
                  assert over >= ${toString (pageSize * 9 / 10)}, f"{over} over {version}"
              with subtest(f"{browser} opens no blocked name"):
                  client.succeed("journalctl --rotate && journalctl --vacuum-time=1s")
                  seen = visit(browser, "blocked")
                  count = refused(protocol)
                  print(f"{browser}: {len(seen)} blocked names arrived, {count} refused over {protocol}")
                  assert seen == [], seen
                  assert count >= ${toString (pageSize * 9 / 10)}, f"only {count} refused over {protocol}"
        '';
      };
    };
}
