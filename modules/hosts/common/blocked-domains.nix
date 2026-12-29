# Blocks domains for every program: nftables hands the start of each connection
# to Suricata, which marks it by the server name the client sends, and rejects
# the marked ones
# (docs/networking/blocked-domains.md).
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
      domains = config.networking.blockedDomains;
      queue = "61";
      # Set once Suricata is done with a connection, so the rest of it stays in
      # the kernel. modules/workloads/sharing/grants.nix owns 0x00f00000.
      doneMark = "0x01000000";
      # Clears doneMark.
      notDone = "0xfeffffff";
      # Set by Suricata on a connection whose name is blocked.
      blockMark = "0x02000000";
      # warp-svc marks its own sockets with this value.
      warpMark = "0x100cf";
      # Seconds after its last packet that Suricata forgets a connection.
      forgetAfter = 10;
      # nftables expressions for a connection's addresses and ports, by family.
      recentKeys = lib.genAttrs [ "ipv4" "ipv6" ] (
        family:
        let
          ip = if family == "ipv4" then "ip" else "ip6";
        in
        "ct original ${ip} saddr . ct original proto-src . ct original ${ip} daddr . ct original proto-dst"
      );
      # Writes a statement once for each family.
      perFamily =
        statement:
        lib.concatLines (
          lib.mapAttrsToList (family: key: "meta nfproto ${family} ${statement family key}") recentKeys
        );
      # Adds a connection to a set, or restarts its timeout there.
      remember =
        set: seconds:
        perFamily (family: key: "update @${set}-${family} { ${key} timeout ${toString seconds}s }");
      # Vendor servers are never on these, and skipping them keeps SSH over the
      # LAN and Mesh working while Suricata is down.
      localCidrs = [
        "0.0.0.0/8"
        "10.0.0.0/8"
        "100.64.0.0/10"
        "127.0.0.0/8"
        "169.254.0.0/16"
        "172.16.0.0/12"
        "192.168.0.0/16"
        "224.0.0.0/3"
      ];
      localCidrs6 = [
        "::1/128"
        "fc00::/7"
        "fe80::/10"
        "ff00::/8"
      ];

      # `*-example.com` matches any name with that ending; a plain name matches
      # itself and its subdomains.
      matchFor =
        domain:
        if lib.hasPrefix "*" domain then
          ''content:"${lib.removePrefix "*" domain}"''
        else
          ''dotprefix; content:".${domain}"'';
      buffers = [
        {
          protocol = "tls";
          match = domain: "tls.sni; ${matchFor domain}; nocase; endswith;";
          onMatch = "bypass;";
        }
        {
          protocol = "quic";
          match = domain: "quic.sni; ${matchFor domain}; nocase; endswith;";
          onMatch = "flowbits:set,blocked;";
        }
        {
          protocol = "http";
          # Suricata lowercases this buffer and refuses nocase on it.
          match = domain: "http.host; ${matchFor domain}; endswith;";
          onMatch = "bypass;";
        }
      ];
      markBlocked = "nfq_set_mark:${blockMark}/${blockMark};";
      blockRules =
        lib.imap1
          (
            sid:
            { buffer, domain }:
            ''alert ${buffer.protocol} any any -> any any (msg:"blocked domain ${domain}"; ${buffer.match domain} ${buffer.onMatch} ${markBlocked} sid:${toString sid}; rev:1;)''
          )
          (
            lib.cartesianProduct {
              buffer = buffers;
              domain = domains;
            }
          );
      # Suricata reads a QUIC name once, and marks every later packet of the connection.
      quicRules = [
        ''alert quic any any -> any any (msg:"QUIC name read"; quic.sni; content:"."; flowbits:set,named; noalert; nfq_set_mark:${doneMark}/${doneMark}; sid:1000000; rev:1;)''
        ''alert udp any any -> any any (msg:"blocked QUIC connection"; flowbits:isset,blocked; noalert; ${markBlocked} sid:1000001; rev:1;)''
        ''alert udp any any -> any any (msg:"allowed QUIC connection"; flowbits:isset,named; flowbits:isnotset,blocked; noalert; nfq_set_mark:${doneMark}/${doneMark}; sid:1000002; rev:1;)''
      ];
      rules = pkgs.writeText "blocked-domains.rules" (lib.concatLines (blockRules ++ quicRules));

      settings = (pkgs.formats.yaml { }).generate "blocked-domains.yaml" {
        default-log-dir = "/run/blocked-domains";
        default-rule-path = "/";
        rule-files = [ "${rules}" ];
        classification-file = "${pkgs.suricata}/etc/suricata/classification.config";
        reference-config-file = "${pkgs.suricata}/etc/suricata/reference.config";
        unix-command.enabled = false;
        stats.enabled = false;
        logging = {
          default-log-level = "notice";
          outputs = [ { console.enabled = true; } ];
        };
        outputs = [
          {
            eve-log = {
              enabled = true;
              # The journal's own socket. The syslog type waits for a slow journal, and
              # every new public connection waits with it; this one drops the entry.
              filetype = "unix_dgram";
              filename = "/run/systemd/journal/dev-log";
              prefix = "blocked-domains: ";
              types = [ { alert = { }; } ];
            };
          }
        ];
        nfq = {
          mode = "accept";
          bypass-mark = doneMark;
          bypass-mask = doneMark;
        };
        # The default drops every flow Suricata did not see from its first
        # packet, which cuts live connections on each restart, and every flow it
        # cannot parse. The memory limits below drop instead, so a full one
        # delays a connection rather than letting it through unread.
        exception-policy = "ignore";
        flow.memcap-policy = "drop-packet";
        defrag.memcap-policy = "drop-packet";
        # Suricata does not see a connection end, and takes a new one from the same
        # source port for the rest of the old one. It has to forget quickly.
        flow-timeouts =
          let
            timeouts = seconds: {
              new = seconds;
              established = seconds;
              closed = seconds;
              bypassed = 1;
              emergency-new = seconds;
              emergency-established = seconds;
              emergency-closed = seconds;
              emergency-bypassed = 1;
            };
          in
          {
            default = timeouts forgetAfter;
            tcp = timeouts forgetAfter;
            udp = timeouts 1;
          };
        stream = {
          # Locally sent packets reach the queue before their checksum is filled in.
          checksum-validation = false;
          drop-invalid = false;
          midstream = true;
          bypass = true;
          inline = "auto";
          memcap-policy = "drop-packet";
          reassembly = {
            depth = "1 MiB";
            memcap-policy = "drop-packet";
          };
        };
        app-layer.protocols = {
          tls = {
            enabled = true;
            encryption-handling = "bypass";
          };
          ssh = {
            enabled = true;
            encryption-handling = "bypass";
          };
          quic.enabled = true;
          http.enabled = true;
        };
      };
      # A rule Suricata cannot load would leave the queue unread.
      checkedSettings =
        pkgs.runCommand "blocked-domains-checked.yaml" { nativeBuildInputs = [ pkgs.suricata ]; }
          ''
            (echo '%YAML 1.1'; echo '---'; cat ${settings}) > config.yaml
            suricata -T --strict-rule-keywords=all -c config.yaml -l .
            cp config.yaml "$out"
          '';
    in
    {
      options.networking.blockedDomains = lib.mkOption {
        type = lib.types.listOf (lib.types.strMatching "(\\*-)?[a-z0-9-]+(\\.[a-z0-9-]+)+");
        default = [ ];
        example = [
          "example.com"
          "*-example.com"
        ];
        description = ''
          Domains no program on this host can open a TLS, QUIC, or HTTP
          connection to. `example.com` covers the name and its subdomains;
          `*-example.com` covers every name that ends in `-example.com`.
        '';
      };

      config = lib.mkIf (domains != [ ]) {
        assertions = [
          {
            assertion = config.networking.nftables.enable;
            message = "networking.blockedDomains needs networking.nftables.enable.";
          }
        ];

        networking.nftables.tables.blocked-domains = {
          family = "inet";
          content = ''
            ${lib.concatStrings (
              lib.mapCartesianProduct
                (
                  { set, family }:
                  ''
                    set ${set}-${family} {
                      type ${family}_addr . inet_service . ${family}_addr . inet_service
                      flags dynamic,timeout
                      timeout 1m
                      size 1048576
                    }
                  ''
                )
                {
                  # TCP connections Suricata still knows, and what it decided on QUIC ones.
                  set = [
                    "recent"
                    "quic-allowed"
                    "quic-refused"
                    "quic-known"
                  ];
                  family = [
                    "ipv4"
                    "ipv6"
                  ];
                }
            )}
            ${lib.concatStrings (
              lib.mapAttrsToList (family: key: ''
                # The connection IDs in use on an address and port pair.
                set quic-id-${family} {
                  typeof ${key} . @th,112,32
                  flags dynamic,timeout
                  timeout 1m
                  size 1048576
                }
              '') recentKeys
            )}
            chain inspect {
              # The reset has to reach the server too. A server that keeps the connection
              # open answers a later one from the same port with a stray packet.
              ct mark & ${blockMark} != 0 tcp flags & rst != 0 return
              meta l4proto udp ct original proto-dst 443 jump recall
              ct mark & ${blockMark} != 0 goto refuse
              meta nfproto ipv4 ct original ip daddr { ${lib.concatStringsSep ", " localCidrs} } return
              meta nfproto ipv6 ct original ip6 daddr { ${lib.concatStringsSep ", " localCidrs6} } return
              # The first packets of a QUIC version 1 or 2 connection are read even
              # on an address and port pair that is done.
              # A peer may clear the second bit (RFC 9287), so no rule tests it alone.
              ct direction original udp dport 443 @th,64,1 1 @th,66,2 0 @th,72,32 0x1 goto quic-start
              ct direction original udp dport 443 @th,64,1 1 @th,66,2 1 @th,72,32 0x6b3343cf goto quic-start
              # Suricata cannot read other versions. Media packets, which can also use
              # this port, start with the bits 10.
              ct direction original udp dport 443 @th,64,2 3 @th,72,32 != { 0x1, 0x6b3343cf } drop
              ct direction reply ct original proto-dst 443 meta l4proto udp @th,64,1 1 @th,72,32 { 0x1, 0x6b3343cf } jump quic-server
              # A source port reused while Suricata still knows its last connection
              # waits: the program's kernel sends the packet again. The kernel can still
              # list the last connection as open, so its state does not matter.
              ct direction original tcp flags & (fin | syn | rst | ack) == syn jump restart
              ct mark & ${doneMark} != 0 return
              # No QUIC handshake completes before Suricata has read an allowed name.
              ct direction reply ct original proto-dst 443 meta l4proto udp @th,64,1 1 @th,66,2 0 @th,72,32 0x1 drop
              ct direction reply ct original proto-dst 443 meta l4proto udp @th,64,1 1 @th,66,2 1 @th,72,32 0x6b3343cf drop
              tcp flags & (syn | ack) != syn jump remember
              # No bypass flag: with no reader the packets are dropped, not let through.
              meta l4proto tcp queue to ${queue}
              meta l4proto udp ct original proto-dst 443 queue to ${queue}
            }

            # The first packets of a QUIC connection can sit in the queue together, each
            # with its own conntrack entry. The kernel keeps one of those entries, so a
            # mark can be lost, and the sets restore it.
            chain recall {
              ${perFamily (family: key: "${key} @quic-refused-${family} ct mark set ct mark | ${blockMark}")}
              ${perFamily (family: key: "${key} @quic-allowed-${family} ct mark set ct mark | ${doneMark}")}
            }

            # Suricata reads one name for each address and port pair. A packet that starts
            # another connection there is dropped until Suricata has forgotten the pair.
            chain quic-start {
              ${perFamily (family: key: "${key} . @th,112,32 @quic-id-${family} goto quic-read")}
              ${perFamily (family: key: "${key} @quic-known-${family} drop")}
              ${perFamily (family: key: "update @quic-id-${family} { ${key} . @th,112,32 timeout 30s }")}
              # An earlier connection's decision does not carry over.
              ct mark set ct mark & ${notDone}
              ${perFamily (family: key: "delete @quic-allowed-${family} { ${key} }")}
              goto quic-read
            }

            chain quic-read {
              ${remember "quic-known" 3}
              ${perFamily (family: key: "${key} != @quic-known-${family} drop")}
              queue to ${queue}
            }

            # The client moves to the connection ID the server chose, which follows the
            # client's own in the header.
            chain quic-server {
              ${lib.concatMapStrings (
                length:
                perFamily (
                  family: key:
                  "@th,104,8 ${toString length} update @quic-id-${family} { ${key} . @th,${toString (120 + 8 * length)},32 timeout 30s }"
                )
              ) (lib.range 0 20)}
            }

            chain restart {
              ${perFamily (family: key: "${key} @recent-${family} drop")}
              ct mark set ct mark & ${notDone}
            }

            chain remember {
              ${remember "recent" (forgetAfter + 1)}
              # A full set cannot hold the connection, so the packet waits too.
              ${perFamily (family: key: "${key} != @recent-${family} drop")}
            }

            # The kernel answers for the vendor, so programs fail at once.
            chain refuse {
              meta l4proto tcp reject with tcp reset
              reject
            }

            # Suricata marks a packet; this carries the mark to its connection.
            chain verdict {
              meta mark & ${blockMark} != 0 ct mark set ct mark | ${blockMark} goto block
              meta mark & ${doneMark} != 0 ct mark set ct mark | ${doneMark} goto done
            }

            chain block {
              meta l4proto tcp jump finished
              meta l4proto udp jump quic-refused
              goto refuse
            }

            chain done {
              meta l4proto tcp jump finished
              meta l4proto udp jump quic-allowed
            }

            chain quic-allowed {
              ${remember "quic-allowed" 10}
            }

            chain quic-refused {
              ${remember "quic-refused" 10}
            }

            chain finished {
              ${remember "recent" 2}
            }

            chain output {
              type filter hook output priority filter + 10; policy accept;
              oifname "lo" accept
              meta mark ${warpMark} ct mark set ct mark | ${doneMark} accept
              ct direction reply accept
              jump inspect
            }

            chain input {
              type filter hook input priority filter + 10; policy accept;
              iifname "lo" accept
              ct direction original accept
              jump inspect
            }

            chain forward {
              type filter hook forward priority filter + 10; policy accept;
              jump inspect
            }

            chain output-verdict {
              type filter hook output priority filter + 20; policy accept;
              jump verdict
            }

            chain input-verdict {
              type filter hook input priority filter + 20; policy accept;
              jump verdict
            }

            chain forward-verdict {
              type filter hook forward priority filter + 20; policy accept;
              jump verdict
            }
          '';
        };

        systemd.services.blocked-domains = {
          description = "Reject connections to blocked domains by server name";
          wantedBy = [ "multi-user.target" ];
          after = [ "nftables.service" ];
          before = [ "network.target" ];
          # Public connections wait on this unit, so it never stops retrying.
          startLimitIntervalSec = 0;
          # A switch restarts it in place instead of stopping it for the whole activation.
          stopIfChanged = false;
          serviceConfig = {
            Type = "notify";
            ExecStart = "${lib.getExe' pkgs.suricata "suricata"} -c ${checkedSettings} --runmode workers -q ${queue}";
            Restart = "always";
            RestartSec = "200ms";
            RuntimeDirectory = "blocked-domains";
            CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
            RestrictAddressFamilies = [
              "AF_NETLINK"
              "AF_UNIX"
            ];
            LockPersonality = true;
            NoNewPrivileges = true;
            PrivateDevices = true;
            PrivateTmp = true;
            ProtectControlGroups = true;
            ProtectHome = true;
            ProtectKernelLogs = true;
            ProtectKernelModules = true;
            ProtectKernelTunables = true;
            ProtectSystem = "strict";
            RestrictNamespaces = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            SystemCallArchitectures = "native";
          };
        };
      };
    };
in
{
  flake.nixosModules = {
    blocked-domains = body;
    hosts-common.imports = [ config.flake.nixosModules.blocked-domains ];
  };
}
