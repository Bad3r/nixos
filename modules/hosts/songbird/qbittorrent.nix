# qBittorrent runs as a service inside the `torrent` network namespace, whose
# only route is a Proton VPN WireGuard tunnel, so nothing it sends can leave
# through the host's routes, WARP's tunnel, or a dropped VPN. The tunnel's
# outer UDP packets are the only thing the host sees, and they ride inside the
# WARP tunnel: the ISP drops a WireGuard flow it can see, so the endpoint stays
# off the nixos-songbird profile's exclude list.
{
  config,
  inputs,
  secretsRoot,
  ...
}:
let
  secretFile = secretsRoot + "/protonvpn.yaml";
  secretExists = builtins.pathExists secretFile;
  # Both halves, as every other secret consumer here gates (services.nix).
  secretsReady = config.flake.lib.nixos.hosts.songbird.sopsRuntimeReady && secretExists;
  privateKeySecret = "protonvpn/wireguard-private-key";

  netns = "torrent";
  netnsUnit = "netns-${netns}.service";
  netnsPath = "/run/netns/${netns}";
  tunnel = "wg-torrent";
  tunnelUnit = "wireguard-${tunnel}.service";
  # nixpkgs' wireguard module names the peer unit after the interface and the
  # peer's own `name`; this is the unit that installs the default route, and
  # it needs the same restart propagation as the interface unit itself.
  tunnelPeerUnitName = "wireguard-${tunnel}-peer-proton";
  qbittorrentUnit = "qbittorrent.service";
  # Proton VPN WireGuard profile "songbird-protonvpn" on server SA#3, generated
  # with NAT-PMP port forwarding on. Proton hands every profile 10.2.0.2/32
  # and answers DNS at 10.2.0.1 inside the tunnel.
  proton = {
    address = "10.2.0.2/32";
    dns = "10.2.0.1";
    endpoint = "79.135.105.132:51820";
    publicKey = "ef+2TRMxo9EYXN1a01zrRfoxyx6uPKTHiFOmWi+6Uzw=";
  };
  # Also the proxy's host port: qBittorrent rejects a Host header naming another.
  webuiPort = 8989;
  webuiUrl = "http://127.0.0.1:${toString webuiPort}";
  ssSocket = "/run/${netns}-ss.sock";
  inherit (config.flake.lib.nixos) _firewallLocalNetworkCidrs _firewallMeshInterface;
  songbirdModule =
    ready:
    {
      config,
      lib,
      pkgs,
      metaOwner,
      ...
    }:
    let
      resolvConf = pkgs.writeText "${netns}-resolv.conf" "nameserver ${proton.dns}\n";
      # An overlay, not a bind over /etc/resolv.conf: the kernel detaches a
      # bind whose file the host recreates, which warp-svc does on every DNS
      # change (docs/apps/cloudflare/warp/troubleshooting.md) and activation on
      # every switch, after which the sandbox reads the host's 127.0.2.2
      # servers that nothing in the namespace answers.
      resolvConfext = pkgs.runCommandLocal "${netns}-resolv-confext" { } ''
        mkdir -p "$out/etc/extension-release.d"
        cp ${resolvConf} "$out/etc/resolv.conf"
        # systemd matches the release file name to the directory name.
        echo "ID=_any" > "$out/etc/extension-release.d/extension-release.$(basename "$out")"
      '';
      downloadDir = "${config.users.users.${metaOwner.username}.home}/Downloads";
      torrentDir = "/data/torrent";
      saveRoots = [
        downloadDir
        "/data/Gaming"
        "/data/media"
        torrentDir
        "/games"
        "/media"
      ];
      # /data mounts nofail, so the boot-time tmpfiles run can come before it.
      onData = lib.partition (lib.hasPrefix "/data/") saveRoots;
      saveRootAcl = lib.concatMapStringsSep "," (user: "u:${user}:rwX,d:u:${user}:rwx") [
        config.services.qbittorrent.user
        metaOwner.username
      ];
      inherit (config.services.qbittorrent) profileDir;
      # Shared by every unit that runs inside the namespace as an unprivileged,
      # dynamically allocated user with no capabilities of its own.
      hardening = {
        NetworkNamespacePath = netnsPath;
        DynamicUser = true;
        CapabilityBoundingSet = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProcSubset = "pid";
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        RestrictAddressFamilies = [ "AF_INET" ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
      };
    in
    {
      imports =
        lib.optionals ready [
          {
            sops.secrets.${privateKeySecret} = {
              sopsFile = secretFile;
              format = "yaml";
              key = "songbird/wireguard_private_key";
              owner = "root";
              group = "root";
              mode = "0400";
              restartUnits = [ "wireguard-${tunnel}.service" ];
            };

            # `ip netns exec torrent` binds this over /etc/resolv.conf on its
            # own; the service reads the same file through its overlay.
            environment.etc."netns/${netns}/resolv.conf".source = resolvConf;

            # The interface is created in the host namespace, which pins its
            # UDP socket to the host's routes, then moved into the namespace,
            # where the peer unit installs the default route over it.
            networking.wireguard.interfaces.${tunnel} = {
              interfaceNamespace = netns;
              privateKeyFile = config.sops.secrets.${privateKeySecret}.path;
              ips = [ proton.address ];
              # WARP's tun is 1300 bytes and IPv4, UDP, and WireGuard framing
              # take 60, so the default 1420 fragmented every full packet.
              mtu = 1240;
              peers = [
                {
                  name = "proton";
                  inherit (proton) publicKey endpoint;
                  # IPv4 only: ipv6.disable=1
                  # (modules/hosts/common/disable-ipv6.nix) leaves no AF_INET6
                  # for the ::/0 route the profile lists.
                  allowedIPs = [ "0.0.0.0/0" ];
                  persistentKeepalive = 25;
                }
              ];
            };

            # Runs as the upstream `qbittorrent` system user (nologin shell,
            # locked password, no home): its only writable paths are the
            # profile and the save roots below.
            services.qbittorrent = {
              enable = true;
              inherit webuiPort;
              # Installed over qBittorrent.conf on every start (nixpkgs module),
              # so a preference changed in the Web UI lasts until the next
              # restart unless it is declared here.
              serverConfig = {
                LegalNotice.Accepted = true;
                BitTorrent.Session = {
                  DefaultSavePath = torrentDir;
                  QueueingSystemEnabled = false;
                  DisableAutoTMMByDefault = false;
                  UseCategoryPathsInManualMode = true;
                  # Under a save root, so the ACLs below let the service write it.
                  TorrentExportDirectory = "${torrentDir}/.torrent";
                  # Twice the upstream defaults.
                  MaxConnections = 1000;
                  MaxConnectionsPerTorrent = 200;
                  MaxUploads = 40;
                  MaxUploadsPerTorrent = 8;
                  MaxActiveCheckingTorrents = 3;
                  AddTrackersFromURLEnabled = true;
                  AdditionalTrackersURL = "https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_all.txt";
                  # The renewal unit below changes the listen port, so trackers
                  # learn it at once instead of at the next announce.
                  ReannounceWhenAddressChanged = true;
                  # The first start with it converts BT_backup into torrents.db.
                  ResumeDataStorageType = "SQLite";
                  PerformanceWarning = true;
                  # bound stop announces at exit
                  ShutdownTimeout = 10;
                };
                Core.AutoDeleteAddedTorrentFile = "Never";
                # libtorrent's own NAT-PMP would race the renewal unit below
                # for the same Proton mapping.
                Network.PortForwardingEnabled = false;
                Preferences = {
                  General = {
                    Locale = "en";
                    StatusbarExternalIPDisplayed = true;
                  };
                  WebUI = {
                    # Every proxied request arrives from 127.0.0.1.
                    Address = "127.0.0.1";
                    LocalHostAuth = false;
                  };
                };
              };
            };
            systemd = {
              services = {
                # Only lo comes up here. The namespace's single route arrives with
                # the tunnel interface, so a process inside has no other way out.
                "netns-${netns}" = {
                  description = "${netns} network namespace";
                  path = [ pkgs.iproute2 ];
                  serviceConfig = {
                    Type = "oneshot";
                    RemainAfterExit = true;
                  };
                  script = ''
                    [ -e ${netnsPath} ] || ip netns add ${netns}
                    ip -n ${netns} link set lo up
                  '';
                  preStop = "ip netns delete ${netns}";
                };

                # The namespace unit owns the namespace, so the tunnel follows its
                # stops and restarts.
                "wireguard-${tunnel}" = {
                  requires = [ netnsUnit ];
                  after = [ netnsUnit ];
                  partOf = [ netnsUnit ];
                };

                # nixpkgs generates this unit from the `peers` entry above; it is
                # the one that installs the default route, and only `partOf` (not
                # the default `requires`/`after` on the interface unit) restarts
                # it together with the interface, so a namespace or key-rotation
                # restart cannot leave wg-torrent up with no route.
                "${tunnelPeerUnitName}" = {
                  partOf = [ tunnelUnit ];
                };

                # The same ACLs for the roots on /data, once it is mounted. The
                # condition leaves the unit inactive while the volume is absent.
                qbittorrent-data-acl = {
                  description = "ACLs on the qBittorrent save roots under /data";
                  wantedBy = [ "multi-user.target" ];
                  after = [ "data.mount" ];
                  before = [ qbittorrentUnit ];
                  unitConfig.ConditionPathIsMountPoint = "/data";
                  serviceConfig = {
                    Type = "oneshot";
                    ExecStart = "${config.systemd.package}/bin/systemd-tmpfiles --create ${
                      pkgs.writeText "qbittorrent-data-acl.conf" (
                        lib.concatMapStrings (root: "A+ ${root} - - - - ${saveRootAcl}\n") onData.right
                      )
                    }";
                    # As systemd-tmpfiles-setup.service: a root that does not exist yet is no failure.
                    SuccessExitStatus = "DATAERR CANTCREAT";
                  };
                };

                qbittorrent = {
                  requires = [ netnsUnit ];
                  wants = [ "wireguard-${tunnel}.target" ];
                  # wireguard-${tunnel}.target has no PartOf=, so a tunnel or
                  # namespace restart omits it from the transaction; order
                  # against the interface and peer units directly.
                  after = [
                    netnsUnit
                    tunnelUnit
                    "${tunnelPeerUnitName}.service"
                    "wireguard-${tunnel}.target"
                  ];
                  # Also tied to the tunnel service itself: libtorrent pins
                  # listen sockets per device, so a key rotation that restarts
                  # wg-torrent (sops restartUnits) must restart qBittorrent too,
                  # not just follow the namespace.
                  partOf = [
                    netnsUnit
                    tunnelUnit
                  ];
                  serviceConfig = {
                    NetworkNamespacePath = netnsPath;
                    # The profile root: mode 0700 and UMask=0077 since resume
                    # data carries private tracker passkeys. systemd applies
                    # the mode on every start and chowns the tree recursively
                    # when the root's owner differs, which is how a profile
                    # written under another user (the desktop-era copy, an
                    # operator restore) becomes the service's without a step.
                    StateDirectory = lib.removePrefix "/var/lib/" profileDir;
                    StateDirectoryMode = "0700";
                    UMask = "0077";
                    # Nothing the service can write is executable: the save
                    # path, the profile, and the shared /tmp (upstream keeps
                    # PrivateTmp off) are noexec, and only the store runs.
                    NoExecPaths = [ "/" ];
                    ExecPaths = [ "/nix/store" ];
                    # The upstream address-family list has no AF_UNIX, so
                    # nss-resolve cannot reach systemd-resolved and lookups fall
                    # through to the dns module reading the overlay's
                    # resolv.conf; blocking the varlink socket keeps that true
                    # if the list ever grows.
                    ExtensionDirectories = [ "${resolvConfext}" ];
                    InaccessiblePaths = [ "-/run/systemd/resolve/io.systemd.Resolve" ];
                    # Upstream hides /home entirely; the tmpfs form admits a bind
                    # of the save path alone.
                    ProtectHome = lib.mkForce "tmpfs";
                    # Not `-`-prefixed: systemd.tmpfiles below must create this
                    # before the unit starts, since BindPaths refuses a missing
                    # source and ProtectHome=tmpfs leaves no way to create it
                    # from inside the unit.
                    BindPaths = [ downloadDir ];
                  };
                };

                # Proton assigns a port per tunnel session and expires the mapping
                # after 60 s, so both protocols are renewed every 45 s and the port
                # is pushed into the running session when it changes.
                qbittorrent-port-forward = {
                  description = "Proton VPN NAT-PMP port renewal for qBittorrent";
                  bindsTo = [ qbittorrentUnit ];
                  after = [ qbittorrentUnit ];
                  wantedBy = [ qbittorrentUnit ];
                  # bindsTo alone can miss a restart: systemd's job coalescing
                  # skips a BindsTo= peer's stop while the target has a pending
                  # restart job, which would leave this loop running with a
                  # `last` cached from before qBittorrent picked a new port.
                  partOf = [
                    netnsUnit
                    qbittorrentUnit
                  ];
                  path = [
                    pkgs.coreutils
                    pkgs.curl
                    pkgs.gnused
                    pkgs.libnatpmp
                  ];
                  serviceConfig = hardening // {
                    Restart = "always";
                    RestartSec = 10;
                  };
                  script = ''
                    mapped() {
                      natpmpc -a 1 0 "$1" 60 -g ${proton.dns} \
                        | sed -n 's/^Mapped public port \([0-9]*\) protocol .*/\1/p'
                    }
                    last=""
                    while :; do
                      udp=$(mapped udp)
                      tcp=$(mapped tcp)
                      if [ -n "$udp" ] && [ "$udp" = "$tcp" ]; then
                        if [ "$udp" != "$last" ]; then
                          # Bounded: a Web UI that accepted the TCP connection but
                          # never answers (stalled recheck, hung alert loop) must
                          # not block this loop past the next mapping's 60 s lease.
                          if curl -fsS -o /dev/null --max-time 10 \
                              --data-urlencode "json={\"listen_port\":$udp}" \
                              ${webuiUrl}/api/v2/app/setPreferences; then
                            echo "listen port set to $udp"
                            last=$udp
                          else
                            echo "could not set listen port $udp through the Web UI" >&2
                          fi
                        fi
                        sleep 45
                      else
                        echo "NAT-PMP mapping failed (udp '$udp', tcp '$tcp')" >&2
                        last=""
                        sleep 10
                      fi
                    done
                  '';
                };

                qbittorrent-webui = {
                  description = "qBittorrent Web UI proxy into the ${netns} namespace";
                  requires = [ qbittorrentUnit ];
                  after = [ qbittorrentUnit ];
                  # See qbittorrent-port-forward above: Requires= alone does not
                  # restart this unit when the namespace or qBittorrent itself
                  # restarts, which strands the proxy's setns() on a deleted
                  # namespace until it is restarted by hand.
                  partOf = [
                    netnsUnit
                    qbittorrentUnit
                  ];
                  # A tunnel or namespace flap can fail this unit's start faster
                  # than the default 5-in-10s burst while it retries; that must
                  # not permanently trip the socket into service-start-limit-hit.
                  startLimitIntervalSec = 0;
                  serviceConfig = hardening // {
                    # Idle timeout: this is a human-driven surface opened a few
                    # times a day, not a reason to hold the namespace open and a
                    # DynamicUser process resident for the machine's uptime.
                    ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd --exit-idle-time=10min 127.0.0.1:${toString webuiPort}";
                  };
                };
              };

              # Read-only `ss -tni` dump of the namespace's TCP sockets per connection
              services."${netns}-ss@" = {
                description = "TCP socket dump of the ${netns} namespace";
                serviceConfig = hardening // {
                  ExecStart = "${pkgs.iproute2}/bin/ss -tni";
                  StandardInput = "socket";
                  StandardOutput = "socket";
                  StandardError = "journal";
                  RestrictAddressFamilies = [ "AF_NETLINK" ];
                  IPAddressDeny = "any";
                };
              };

              # tmpfiles, not `-`-prefixed BindPaths, owns creating the save
              # path: xdg-user-dirs only creates ~/Downloads at the owner's
              # first graphical login, which has no ordering against this unit.
              tmpfiles.settings."10-qbittorrent-save-path".${downloadDir}.d = {
                user = metaOwner.username;
                group = "users";
                # Creation only: a chmod of the existing directory resets its
                # ACL mask to r-x, which `A+` never recalculates.
                mode = ":0755";
              };

              # The service reaches the owner's trees through ACLs alone. The
              # default entries make any folder the owner creates a save path
              # at once and keep the owner in charge of what the service
              # writes; the recursive walk covers what predates them or came
              # in by mv. A file of its own, sorted after the one above: in
              # one file the attribute order would put `A+` ahead of `d`, and
              # tmpfiles skips an ACL on a path that does not exist yet.
              # The /data roots need no bind (ProtectSystem=full) and get no `d`
              # rule: /data mounts nofail, so one would create them on the root
              # filesystem on a boot without the volume.
              tmpfiles.settings."20-qbittorrent-save-path-acl" = lib.genAttrs onData.wrong (_: {
                "A+".argument = saveRootAcl;
              });

              sockets."${netns}-ss" = {
                description = "TCP socket dump of the ${netns} namespace";
                wantedBy = [ "sockets.target" ];
                listenStreams = [ ssSocket ];
                socketConfig = {
                  Accept = true;
                  SocketUser = metaOwner.username;
                  SocketMode = "0600";
                  MaxConnections = 4;
                };
              };

              sockets.qbittorrent-webui = {
                description = "qBittorrent Web UI proxy socket";
                wantedBy = [ "sockets.target" ];
                socketConfig = {
                  ListenStream = "0.0.0.0:${toString webuiPort}";
                  # The UI asks no login of a proxied caller, so no workload may connect.
                  IPAddressDeny = "172.16.0.0/12";
                };
              };
            };

            networking.firewall = {
              interfaces.${_firewallMeshInterface}.allowedTCPPorts = [ webuiPort ];
              extraInputRules = "ip saddr { ${lib.concatStringsSep ", " _firewallLocalNetworkCidrs} } tcp dport ${toString webuiPort} accept";
            };
          }
        ]
        ++ lib.optionals (!ready) [
          {
            warnings = [
              (
                if secretExists then
                  "songbird qBittorrent service skipped because flake.lib.nixos.hosts.songbird.sopsRuntimeReady is false."
                else
                  "songbird qBittorrent service skipped because ${toString secretFile} is missing."
              )
            ];
          }
        ];
    };

in
{
  configurations.nixos.songbird.module = songbirdModule secretsReady;

  perSystem =
    { lib, pkgs, ... }:
    let
      # CI has no VPN profile. Evaluate the enabled module with an inert secret option.
      songbirdCfg =
        (inputs.nixpkgs.lib.nixosSystem {
          modules = [
            (songbirdModule true)
            {
              options.sops.secrets = lib.mkOption { type = lib.types.attrs; };
              config = {
                nixpkgs.pkgs = pkgs;
                _module.args.metaOwner.username = "fixture";
                boot.isContainer = true;
                system.stateVersion = "26.05";
              };
            }
          ];
        }).config;
      after = songbirdCfg.systemd.services.qbittorrent.after or [ ];
      missing = lib.filter (unit: !lib.elem unit after) [
        netnsUnit
        tunnelUnit
        "${tunnelPeerUnitName}.service"
      ];
    in
    {
      checks."songbird/qbittorrent-ordering" =
        if missing != [ ] then
          throw "songbird/qbittorrent-ordering: qbittorrent.service is missing after dependencies: ${lib.concatStringsSep ", " missing}"
        else
          pkgs.runCommandLocal "songbird-qbittorrent-ordering-ok" { } "touch $out";
    };
}
