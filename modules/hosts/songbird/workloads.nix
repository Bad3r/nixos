{
  config,
  lib,
  secretsRoot,
  ...
}:
let
  policy = config.flake.lib.nixos.hosts.songbird;
  inherit (policy) win11;
  songbird = config.flake.nixosConfigurations.songbird;
  nixosDevImage = config.flake.nixosConfigurations.nixos-dev.config.system.build.images.qemu-efi;
  secretFile = secretsRoot + "/workloads.yaml";
  spannerOmniImage = builtins.fromJSON (builtins.readFile ./_spanner-omni-image.json);
  # Both halves, as every other secret consumer here gates (services.nix).
  win11Ready = policy.sopsRuntimeReady && builtins.pathExists secretFile;
  withOffice = win11.officeInstaller != null;
in
{
  perSystem.workloads.artifacts = {
    virtio-win = songbird.pkgs.virtio-win.src;
  }
  // lib.optionalAttrs win11Ready {
    win11-seed = songbird.config.workloads.guests.win11.windows.seedIso;
  };

  configurations.nixos.songbird.module =
    {
      config,
      metaOwner,
      pkgs,
      ...
    }:
    let
      # Installation inputs stay declared only while win11 lists install media.
      win11Installing = config.workloads.guests.win11.install.media != [ ];
      openshell = config.programs.openshell.extended;
      openshellTarget = lib.optional openshell.enable "host:openshell";
      sunshine = config.services.sunshine.extended;
    in
    {
      imports =
        lib.optionals win11Ready [
          {
            sops.secrets."workloads/win11/password" = {
              sopsFile = secretFile;
              format = "yaml";
              key = "win11_password";
              owner = "root";
              group = "root";
              mode = "0400";
            };

            workloads = {
              media = lib.mkMerge [
                (lib.mkIf win11Installing {
                  win11-iso = {
                    source = win11.installIso;
                    sha256 = win11.installIsoSha256;
                  };
                })
                (lib.mkIf withOffice { office-setup = win11.officeInstaller; })
              ];

              # Drivers to install by hand; an image, so a stale out-link only
              # matters before the first define.
              images = lib.mkIf win11Installing { virtio-win.expected = "${pkgs.virtio-win.src}"; };

              grants.allow = lib.mkIf openshell.enable [
                {
                  from = [ "guest:win11" ];
                  to = [ "host:openshell" ];
                  maxTtl = "24h";
                }
              ];
              guests.win11 = {
                uuid = "7d586a9c-6290-4ece-9593-b8b0b7c26300";
                kind = "windows";
                trust = "trusted";
                inherit (win11) memory vcpus;
                cpuset = win11.cpus;
                disks.root.size = win11.disk;
                interfaces.lan = {
                  network = "desktop";
                  hostOffset = 11;
                };
                links = lib.optional sunshine.enable "host:sunshine";
                install = {
                  media = [ "win11-iso" ];
                  images = [ "virtio-win" ];
                };
                windows = {
                  account = {
                    name = metaOwner.username;
                    authorizedKeys = metaOwner.sshKeys ++ [ metaOwner.workloadsSshPublicKey ];
                  };
                  timeZone = "Arab Standard Time";
                  services.ssh.port = 22;
                  office.installer = lib.mkIf withOffice "office-setup";
                };
              };
            };
          }
        ]
        ++ lib.optionals (!win11Ready) [
          {
            warnings = [ "songbird win11 guest skipped because ${toString secretFile} is missing." ];
          }
        ];

      systemd.tmpfiles.settings."10-spanner-omni"."/var/lib/spanner-omni".d = {
        mode = "0750";
        user = "root";
        group = "root";
      };

      virtualisation.oci-containers.containers.svc-spanner-omni = {
        cmd = [
          "start-single-server"
          # Required behind workloads.services DNAT (127.0.0.1:15000 -> 172.16.3.10:15000).
          "--listen-addresses=0.0.0.0"
          # Default 30m0s exceeds podman stop's timeout; 3 groups * 15s fits under --stop-timeout=60.
          "--stop-delay=15s"
        ];
        extraOptions = [
          # Developer Edition stays non-expiring only at <= 4 vCPUs; 4 GiB/vCPU recommended.
          "--cpus=4"
          # --cpus is only a quota; the cpuset (E-cores) also limits the affinity mask that nproc reads.
          "--cpuset-cpus=20-23"
          "--memory=16g"
          "--stop-timeout=60"
        ];
      };

      workloads = {
        host.services = {
          dev = {
            # 8989 is the qBittorrent Web UI (qbittorrent.nix), which no workload may reach.
            ports = [
              {
                from = 8000;
                to = 8988;
              }
              {
                from = 8990;
                to = 8999;
              }
            ];
            bind = "any";
            grantable = true;
          };

          openshell = lib.mkIf openshell.enable {
            ports = [ openshell.gatewayPort ];
            bind = "any";
            grantable = true;
          };

          sunshine = lib.mkIf sunshine.enable {
            ports =
              sunshine.clientTcpPorts
              ++ map (port: {
                inherit port;
                proto = "udp";
              }) sunshine.clientUdpPorts;
            bind = "any";
            grantable = true;
          };
        };

        grants.allow = [
          {
            from = [ "sbx-*" ];
            to = [ "host:dev" ] ++ openshellTarget;
          }
          {
            from = [ "guest:nixos-dev" ];
            to = [ "host:dev" ] ++ openshellTarget;
            maxTtl = "24h";
          }
        ];

        networks = {
          default = {
            egress = "warp";
            isolatePeers = true;
            libvirt = {
              enable = true;
              uuid = "3f2781e9-4ec0-4023-9e00-82d7c6eee665";
              dhcp = {
                start = 100;
                end = 254;
              };
            };
          };

          # Declared trusted guests; their reservations sit below the DHCP range.
          desktop = {
            egress = "warp";
            libvirt = {
              enable = true;
              uuid = "e4fd11ec-c82a-440f-b072-8bf3c18f0127";
              dhcp = {
                start = 100;
                end = 254;
              };
            };
          };

          # sbx sandboxes on `--net egress`; none holds a reservation, so the pool spans the subnet.
          sbx = {
            egress = "warp";
            isolatePeers = true;
            libvirt = {
              enable = true;
              uuid = "ba3452f4-c558-479f-9ec4-c10cdf3f85cc";
              dhcp = {
                start = 2;
                end = 254;
                leaseMinutes = 10;
                clientNames = false;
              };
              autostart = true;
              sessionAttach = true;
              bindLeases = true;
            };
          };

          # Airgapped rootful Podman network for local Spanner Omni.
          spanner = {
            egress = "none";
            isolatePeers = true;
            podman.enable = true;
          };
        };

        services.spanner-omni = {
          # Tag stays in _spanner-omni-image.json for tracking; omit it here because
          # Podman's docker:// transport rejects tag@digest references.
          image = "${spannerOmniImage.repository}@${spannerOmniImage.digest}";
          network = "spanner";
          address = 10;
          ports = [
            {
              host = 15000;
              container = 15000;
            }
          ];
          volumes = [ "/var/lib/spanner-omni:/spanner:idmap" ];
          autostart = true;
        };

        images.nixos-dev = {
          expected = "${nixosDevImage}/${nixosDevImage.passthru.filePath}";
        };

        guests.nixos-dev = {
          uuid = "f139f439-7d72-4b70-a25a-b9017a5fcddd";
          kind = "nixos";
          trust = "trusted";
          memory = 8192;
          vcpus = 4;
          display = "headless";
          disks.root = {
            size = 64;
            seed = "nixos-dev";
          };
          interfaces.lan = {
            network = "desktop";
            hostOffset = 10;
          };
        };
      };
    };
}
