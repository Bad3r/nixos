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
      # Set by Suricata on a connection whose name is blocked.
      blockMark = "0x02000000";
      # warp-svc marks its own sockets with this value.
      warpMark = "0x100cf";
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
        }
        {
          protocol = "quic";
          match = domain: "quic.sni; ${matchFor domain}; nocase; endswith;";
        }
        {
          protocol = "http";
          # Suricata lowercases this buffer and refuses nocase on it.
          match = domain: "http.host; ${matchFor domain}; endswith;";
        }
      ];
      blockRules =
        lib.imap1
          (
            sid:
            { buffer, domain }:
            ''alert ${buffer.protocol} any any -> any any (msg:"blocked domain ${domain}"; ${buffer.match domain} nfq_set_mark:${blockMark}/${blockMark}; sid:${toString sid}; rev:1;)''
          )
          (
            lib.cartesianProduct {
              buffer = buffers;
              domain = domains;
            }
          );
      # Suricata has no bypass setting for QUIC.
      quicDoneRule = ''alert quic any any -> any any (msg:"QUIC name read"; quic.sni; content:"."; noalert; bypass; sid:1000000; rev:1;)'';
      rules = pkgs.writeText "blocked-domains.rules" (lib.concatLines (blockRules ++ [ quicDoneRule ]));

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
              filetype = "syslog";
              identity = "blocked-domains";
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
        # packet, which cuts live connections on each restart.
        exception-policy = "ignore";
        stream = {
          # Locally sent packets reach the queue before their checksum is filled in.
          checksum-validation = false;
          drop-invalid = false;
          midstream = true;
          bypass = true;
          inline = "auto";
          reassembly.depth = "1 MiB";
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
            chain inspect {
              ct mark & ${blockMark} != 0 goto refuse
              ct mark & ${doneMark} != 0 return
              meta nfproto ipv4 ct original ip daddr { ${lib.concatStringsSep ", " localCidrs} } return
              # No bypass flag: with no reader the packets are dropped, not let through.
              meta l4proto tcp queue to ${queue}
              meta l4proto udp ct original proto-dst 443 queue to ${queue}
            }

            # The kernel answers for the vendor, so programs fail at once.
            chain refuse {
              meta l4proto tcp reject with tcp reset
              reject
            }

            # Suricata marks a packet; this carries the mark to its connection.
            chain verdict {
              meta mark & ${blockMark} != 0 ct mark set ct mark | ${blockMark} goto refuse
              meta mark & ${doneMark} != 0 ct mark set ct mark | ${doneMark}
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
