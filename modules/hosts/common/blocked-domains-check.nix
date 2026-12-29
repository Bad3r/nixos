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
            const once = (host, path = "/") => fetch("https://" + host + path, { mode: "no-cors", cache: "no-store" });
            const get = (host) => once(host).then(() => once(host));
            Promise.allSettled(${builtins.toJSON (manyNames domain)}.map(get)).then((results) => {
              const failed = results.filter((result) => result.status === "rejected").length;
              // Chromium has no TCP to fall back to here, and this can land on a port just refused.
              const done = () => once("done.other.test", "/failed-" + failed).catch(() => setTimeout(done, 500));
              done();
            });
          </script>
        '';

      certNames = {
        allowed = allowed ++ [
          "*.other.test"
          "*.many.other.test"
        ];
        blocked = blocked ++ [ "*.many.vendor.test" ];
      };
      cert = pkgs.runCommandLocal "blocked-domains-cert" { nativeBuildInputs = [ pkgs.openssl ]; } ''
        mkdir "$out"
        key=(-newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650)
        openssl req -x509 "''${key[@]}" -subj "/CN=test CA" -keyout ca.key -out "$out/ca.pem"
        # One certificate for both groups would let a browser send a blocked name
        # over a connection it opened for an allowed one.
        ${lib.concatStrings (
          lib.mapAttrsToList (group: names: ''
            openssl req -x509 "''${key[@]}" -subj /CN=test -CA "$out/ca.pem" -CAkey ca.key \
              -addext basicConstraints=critical,CA:FALSE \
              -addext "subjectAltName=${lib.concatMapStringsSep "," (name: "DNS:${name}") names}" \
              -keyout "$out/${group}-key.pem" -out "$out/${group}.pem"
            openssl x509 -in "$out/${group}.pem" -pubkey -noout | openssl pkey -pubin -outform der \
              | openssl dgst -sha256 -binary | openssl base64 -A > "$out/${group}.spki"
          '') certNames
        )}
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
          # A refused connection stays open on this side until it times out.
          eventsConfig = "worker_connections 16384;";
          appendConfig = "worker_rlimit_nofile 32768;";
          commonHttpConfig = ''
            log_format names '$server_protocol $host sni=$ssl_server_name $request_uri';
            access_log /var/log/nginx/names.log names;
          '';
          virtualHosts =
            let
              host = group: {
                addSSL = true;
                quic = true;
                http3 = true;
                sslCertificate = "${cert}/${group}.pem";
                sslCertificateKey = "${cert}/${group}-key.pem";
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
            in
            {
              allowed = host "allowed" // {
                default = true;
                reuseport = true;
              };
              blocked = host "blocked" // {
                serverName = "~^(.*[.-])?vendor[.]test$";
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
      # Sends each UDP packet back.
      mirror = pkgs.writeText "mirror.py" ''
        import socket

        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.bind(("", 443))
        while True:
            sock.sendto(*sock.recvfrom(2048))
      '';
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
              pkgs.conntrack-tools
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

          with subtest("a reused source port is read again"):
              ports = iter(range(20000, 21000))
              for kind, flags in {
                  "TCP": "--http1.1 -H 'Connection: close'",
                  "QUIC": "--http3-only",
              }.items():
                  fixed = f"{flags} --max-time 20 --local-port {next(ports)}"
                  for load in range(2):
                      if load and kind == "QUIC":
                          assert client.execute(curl("other.test", flags=fixed))[0] == 55
                          time.sleep(4)
                      start = time.monotonic()
                      assert "reached" in client.succeed(curl("other.test", flags=fixed))
                      print(f"{kind} allowed name on one port: {time.monotonic() - start:.1f} s")
                  for first in ("other.test", "vendor.test"):
                      for attempt in range(6):
                          fixed = f"{flags} --local-port {next(ports)}"
                          client.execute(curl(first, flags=fixed))
                          # Suricata has forgotten the first connection after three seconds.
                          if kind == "QUIC" and attempt >= 4:
                              time.sleep(4)
                          server.succeed("truncate -s 0 /var/log/nginx/names.log")
                          status, output = client.execute(curl("vendor.test", flags=fixed) + " 2>&1")
                          print(f"{kind} port reused after {first}: exit {status}: {output}")
                          assert status not in (0, 45), f"{status} {output}"
                          assert names() == "", names()

          # Suricata has finished with the TLS connection and is still reading the HTTP one.
          stale = {
              "https": (443, "sleep 60 | openssl s_client -connect {public}:443 -servername other.test -bind 0.0.0.0:{port}"),
              "http": (80, "(echo GET / HTTP/1.1; echo Host: other.test; echo; sleep 60) | socat - TCP:{public}:80,crlf,sourceport={port}"),
          }
          for scheme, (service, command) in stale.items():
              with subtest(f"a connection the kernel still lists as open does not cover a new one, {scheme}"):
                  port = next(ports)
                  command = command.format(public=public, port=port)
                  client.succeed(f"systemd-run --unit stale-{scheme} --setenv=PATH=$PATH sh -c '{command}'")
                  time.sleep(2)
                  # Both ends lose the connection without a packet that conntrack could see.
                  client.succeed(
                      "nft add table inet silent",
                      "nft add chain inet silent input '{ type filter hook prerouting priority -300; }'",
                      "nft add chain inet silent output '{ type filter hook output priority -300; }'",
                      f"nft add rule inet silent input tcp dport {port} drop",
                      f"nft add rule inet silent output tcp sport {port} drop",
                      f"ss -K sport = :{port}",
                  )
                  server.succeed(f"ss -K dport = :{port}")
                  client.succeed("nft delete table inet silent")
                  assert "ESTABLISHED" in client.succeed(f"conntrack -L -p tcp --orig-port-src {port} --orig-port-dst {service}")
                  server.succeed("truncate -s 0 /var/log/nginx/names.log")
                  fixed = f"--http1.1 --max-time 20 --local-port {port}"
                  status, output = client.execute(curl("vendor.test", scheme=scheme, flags=fixed) + " 2>&1")
                  print(f"{scheme} over a stale entry: exit {status}: {output}")
                  assert status not in (0, 28, 45), f"{status} {output}"
                  assert names() == "", names()

          with subtest("a QUIC connection that names no server fails"):
              for before in (None, "other.test"):
                  fixed = f"--http3-only --local-port {next(ports)}"
                  if before:
                      assert "reached" in client.succeed(curl(before, flags=fixed))
                      time.sleep(4)
                  status, output = client.execute(f"curl -sSk --max-time 5 {fixed} https://{public}/ 2>&1")
                  print(f"QUIC without a name after {before}: exit {status}: {output}")
                  assert status not in (0, 45), f"{status} {output}"

          with subtest("a QUIC handshake that waits in the queue as a whole"):
              # The client ignores the refusal and keeps sending.
              client.succeed(
                  "nft add table inet deaf",
                  "nft add chain inet deaf input '{ type filter hook input priority 0; }'",
                  "nft add rule inet deaf input icmp type destination-unreachable drop",
              )
              for domain, expected in (("other.test", True), ("vendor.test", False)):
                  server.succeed("truncate -s 0 /var/log/nginx/names.log")
                  client.succeed("systemctl kill --signal=STOP blocked-domains.service")
                  # One unit starts them all. curl gives up on a QUIC connection after ten
                  # seconds, which one unit each can use up on a slow machine.
                  commands = " & ".join(curl(f"n{n}.many.{domain}", flags="--http3-only --max-time 18") for n in range(20))
                  client.succeed(f"systemd-run --setenv=PATH=$PATH sh -c \"{commands} & wait\"")
                  time.sleep(2)
                  client.succeed("systemctl kill --signal=CONT blocked-domains.service")
                  # The late replies make curl wait about six seconds before it sends again.
                  time.sleep(12)
                  arrived = len(names().splitlines())
                  print(f"queued QUIC handshakes, {domain}: {arrived} of 20 arrived")
                  assert arrived == (20 if expected else 0), names()
              client.succeed("nft delete table inet deaf")

          with subtest("a stalled journal does not hold back connections"):
              client.succeed("systemctl kill --signal=STOP systemd-journald.service")
              blocked_loop = "seq 400 | xargs -P 8 -I{} timeout 5 " + curl("vendor.test", flags="-o /dev/null")
              client.execute(f"{blocked_loop} 2>/dev/null")
              for flags in ("--http2", "--http3-only"):
                  assert "reached" in client.succeed(curl("other.test", flags=flags))
              client.succeed("systemctl kill --signal=CONT systemd-journald.service")

          with subtest("a connection that was idle before it named its server is still read"):
              server.succeed("truncate -s 0 /var/log/nginx/names.log")
              for name, reached in (("other.test", True), ("vendor.test", False)):
                  request = f"(sleep 13; printf 'GET / HTTP/1.1\\r\\nHost: {name}\\r\\n\\r\\n'; sleep 1)"
                  output = client.execute(f"{request} | socat -t 2 - TCP:{public}:80 2>&1")[1]
                  assert ("reached" in output) == reached, f"{name}: {output}"
              assert "vendor.test" not in names(), names()

          with subtest("unusual QUIC packets do not get around the block"):
              used = next(ports)
              assert "reached" in client.succeed(curl("other.test", flags=f"--http3-only --local-port {used}"))
              server.succeed("systemctl stop nginx")
              server.succeed("systemd-run --unit mirror ${lib.getExe pkgs.python3} ${mirror}")
              time.sleep(4)
              identifiers = r"\010abcdefgh\000\000"
              # Media packets share the first bit with QUIC and have to pass.
              for label, header, port, passes in (
                  ("media", r"\200\140\001\002\003", next(ports), True),
                  ("version 1", r"\300\000\000\000\001", next(ports), False),
                  ("version 1 without the fixed bit", r"\200\000\000\000\001", next(ports), False),
                  ("version 1 without the fixed bit, used port", r"\200\000\000\000\001", used, False),
                  ("draft 29", r"\300\377\000\000\035", next(ports), False),
                  ("media again", r"\200\140\001\002\004", next(ports), True),
              ):
                  time.sleep(1)
                  packet = f"(printf '{header}{identifiers}'; head -c 1184 /dev/zero)"
                  size = client.execute(f"{packet} | socat -b 1200 -t 2 - UDP:{public}:443,sourceport={port} 2>/dev/null | wc -c")[1].strip()
                  print(f"QUIC packet, {label}: {size} bytes came back")
                  assert (size != "0") == passes, f"{label}: {size}"
              server.succeed("systemctl stop mirror", "systemctl start nginx")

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
              for flags in ("--http2", "--http3-only"):
                  assert "reached" in client.succeed(curl("other.test", ip=private, flags=flags))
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
            networking = {
              # Chromium cancels its requests when an address appears or changes.
              useDHCP = false;
              enableIPv6 = false;
              hosts.${serverIp} = pageHosts;
            };
            virtualisation.memorySize = 3072;
            virtualisation.cores = 4;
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
                  # Firefox otherwise moves to TCP when QUIC takes 100 ms, as in a busy VM.
                  "network.http.http3.backup_timer_delay" = 10000;
                  "network.http.http3.alt-svc-mapping-for-testing" = lib.concatMapStringsSep "," (
                    name: "${name};h3=:443"
                  ) pageHosts;
                }
              );
            };
          };
        };

        testScript = ''
          import time
          from datetime import timedelta
          from itertools import count

          spki = ",".join(open(f"${cert}/{group}.spki").read() for group in ("allowed", "blocked"))
          flags = f"--ignore-certificate-errors-spki-list={spki} --host-resolver-rules='MAP * ${serverIp}'"
          chromium = f"chromium --headless --no-sandbox --disable-gpu --user-data-dir=/tmp/profile {flags}"
          browsers = {
              "chromium-quic": f"{chromium} --origin-to-force-quic-on='*'",
              "chromium-tcp": f"{chromium} --disable-quic",
              "firefox-quic": "firefox --headless --no-remote --profile /tmp/profile",
          }

          units = count()

          def visit(browser, group):
              """Opens the page and returns the lines the server logged for the group's names."""
              unit = f"browser-{next(units)}"
              server.succeed("truncate -s 0 /var/log/nginx/names.log")
              client.succeed(
                  "rm -rf /tmp/profile; mkdir /tmp/profile",
                  f"systemd-run --unit {unit} --setenv=HOME=/tmp/profile --setenv=PATH=$PATH sh -c \"exec {browsers[browser]} https://page.other.test/{group}\"",
              )
              try:
                  server.wait_until_succeeds("grep -q ' done.other.test' /var/log/nginx/names.log", timeout=timedelta(seconds=90))
              finally:
                  print(client.succeed(f"journalctl -u {unit} --no-pager | tail -5"))
                  client.succeed(f"systemctl stop {unit} || true")
              lines = [line.split() for line in server.succeed("cat /var/log/nginx/names.log").splitlines()]
              failed = next(int(line[3].removeprefix("/failed-")) for line in lines if line[1] == "done.other.test")
              return [line for line in lines if ".many." in line[1]], failed

          def logged():
              return int(client.succeed(
                  "journalctl -t blocked-domains -o cat | grep 'blocked domain vendor.test'"
                  " | grep -oE 'n[0-9]+[.]many[.]vendor[.]test' | sort -u | wc -l"
              ))

          start_all()
          server.wait_for_unit("nginx.service")
          client.wait_for_unit("blocked-domains.service")
          client.succeed("ping -c 1 ${serverIp}")

          for browser in browsers:
              version = "HTTP/2.0" if browser == "chromium-tcp" else "HTTP/3.0"
              with subtest(f"{browser} opens every allowed name"):
                  seen, failed = visit(browser, "allowed")
                  opened = {line[1] for line in seen}
                  print(f"{browser}: {len(opened)} allowed names arrived, {failed} failed")
                  assert (len(opened), failed) == (${toString pageSize}, 0), opened
                  over = sum(line[0] == version for line in seen)
                  print(f"{browser}: {over} of {len(seen)} requests over {version}")
                  assert over >= len(seen) * 0.9, f"{over} over {version}"
              with subtest(f"{browser} opens no blocked name"):
                  for load in range(3):
                      client.succeed("journalctl --rotate && journalctl --vacuum-time=1s")
                      start = time.monotonic()
                      seen, failed = visit(browser, "blocked")
                      took = time.monotonic() - start
                      print(f"{browser}: {len(seen)} blocked names arrived, {failed} failed in {took:.0f} s, {logged()} logged")
                      assert seen == [], seen
                      assert failed == ${toString pageSize}, f"only {failed} failed"
                      assert logged() > 0, "no refusal in the journal"
        '';
      };
    };
}
