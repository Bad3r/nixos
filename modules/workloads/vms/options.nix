_:
let
  optionsModule =
    {
      config,
      lib,
      metaOwner,
      ...
    }:
    let
      inherit (lib) types;
      inherit (config.workloads) networks;
      renderShare = import ./_render-share.nix { inherit lib; };

      # libvirt reports UUIDs in lowercase.
      uuidType = types.strMatching "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";

      hostOffset =
        description:
        lib.mkOption {
          type = types.ints.between 2 254;
          inherit description;
        };

      networkModule = {
        options.libvirt = {
          enable = lib.mkEnableOption "a libvirt network on this registry entry";

          uuid = lib.mkOption {
            type = uuidType;
            description = ''
              Identity of the libvirt network. The reconciler finds the network
              by this UUID; the name and bridge follow the attribute name.
            '';
          };

          dhcp = {
            start = hostOffset "Host part of the first address the DHCP range hands out.";
            end = hostOffset "Host part of the last address the DHCP range hands out.";

            leaseMinutes = lib.mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
              description = "Lease time of the DHCP range in minutes; null keeps libvirt's hour.";
            };

            clientNames = lib.mkOption {
              type = types.bool;
              default = true;
              description = "Whether the resolver answers the hostnames DHCP clients send.";
            };
          };

          autostart = lib.mkOption {
            type = types.bool;
            default = true;
            description = ''
              Whether libvirtd starts the network with the daemon. The
              reconciler also starts an inactive autostart network after
              defining it. A `bindLeases` network never autostarts in libvirt;
              its unit starts it once the lease table is loaded.
            '';
          };

          sessionAttach = lib.mkOption {
            type = types.bool;
            default = false;
            description = "Whether `qemu:///session` guests may attach to the bridge through qemu-bridge-helper.";
          };

          bindLeases = lib.mkOption {
            type = types.bool;
            default = false;
            description = ''
              Whether each guest port may send from a single MAC that no
              other port holds, and IPv4 and ARP only from an address the
              network's DHCP server leased to that MAC. DHCP to the gateway
              passes only when it names that MAC as the client, and the
              server ignores client identifiers, so a port holds one lease
              at a time; that caps `dhcp.leaseMinutes` at 60. ARP probes
              pass, other frame types are dropped, and the bridge learns no
              address from link-local frames.
            '';
          };
        };
      };

      mediaModule =
        { name, ... }:
        {
          options = {
            path = lib.mkOption {
              type = types.str;
              readOnly = true;
              default = "/var/lib/workloads/media/${name}";
              defaultText = lib.literalExpression ''"/var/lib/workloads/media/<name>"'';
              description = "Path of the staged copy.";
            };

            source = lib.mkOption {
              # A string, so the file never enters the store.
              type = types.strMatching "/.+";
              description = "Absolute runtime path of the regular file to stage, read with the owner's permissions.";
            };

            sha256 = lib.mkOption {
              type = types.nullOr (types.strMatching "[0-9a-f]{64}");
              default = null;
              description = "Hex SHA-256 the staged copy must match.";
            };
          };
        };

      imageModule =
        { name, ... }:
        {
          options = {
            artifact = lib.mkOption {
              type = types.str;
              default = name;
              description = "`legacyPackages.<system>.workloads` attribute that builds the image.";
            };

            outLink = lib.mkOption {
              type = types.strMatching "/.+";
              default = "/var/lib/workloads/images/${name}";
              description = "`nix build --out-link` result that keeps the image alive.";
            };

            expected = lib.mkOption {
              # Without string context, so the image stays out of the closure.
              type = types.strMatching "/nix/store/.+";
              apply = builtins.unsafeDiscardStringContext;
              description = ''
                Store path of the image: the build output, followed by
                the image's path inside it when the output is a directory.
                While `outLink` does not lead to it, a guest that libvirt has
                not defined and whose disk is missing stays undefined.
              '';
            };
          };
        };

      diskModule = {
        options = {
          size = lib.mkOption {
            type = types.ints.positive;
            description = ''
              Virtual size in GiB. A disk is created at this size on its
              guest's first define and never resized; a declared size below the
              image's virtual size fails the guest unit.
            '';
          };

          bus = lib.mkOption {
            type = types.enum [
              "virtio"
              "sata"
            ];
            default = "virtio";
            description = "Bus the disk attaches to.";
          };

          seed = lib.mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "`workloads.images` entry the disk is copied from when it is created; null creates an empty disk.";
          };
        };
      };

      interfaceModule = {
        options = {
          network = lib.mkOption {
            type = types.str;
            description = "`workloads.networks` entry with a libvirt network.";
          };

          hostOffset = hostOffset "Host part of the address the network's DHCP server reserves for this interface; it lies outside the DHCP range.";
        };
      };

      shareModule =
        { name, config, ... }:
        {
          options = {
            enable = lib.mkOption {
              type = types.bool;
              default = true;
              description = "Whether the guest gets the share.";
            };

            hostPath = lib.mkOption {
              type = types.strMatching "/[^\"&<>]*";
              description = ''
                Host directory the share exports. It must exist when the guest
                starts, and the owner's uid or primary group needs access to
                it: virtiofsd drops supplementary groups.
              '';
            };

            readOnly = lib.mkOption {
              type = types.bool;
              default = false;
              description = "Whether virtiofsd refuses every write to the share.";
            };

            owner = lib.mkOption {
              type = types.str;
              default = metaOwner.username;
              defaultText = lib.literalExpression "metaOwner.username";
              description = ''
                Host account other than root that virtiofsd runs as, with its
                primary group and no supplementary groups. Guest root and the
                guest uid and gid equal to the owner's write as the owner; any
                other guest uid or gid gets EINVAL.
              '';
            };

            mountPoint = lib.mkOption {
              type = types.nullOr (types.strMatching "/.+");
              default = "/mnt/${name}";
              defaultText = lib.literalExpression ''"/mnt/<tag>"'';
              description = "Where a guest built on `workloads-guest-base` mounts the share; null leaves it unmounted.";
            };

            runtime = lib.mkOption {
              type = types.bool;
              default = false;
              description = ''
                Whether the share stays out of the definition, to be attached
                to the running guest with `deviceXml`. The guest still gets the
                shared memory backing hot-plug needs, and its mount is `noauto`.
              '';
            };

            deviceXml = lib.mkOption {
              type = types.str;
              readOnly = true;
              default = renderShare {
                tag = name;
                inherit (config) hostPath readOnly;
                # Stable across switches, so a live definition never points at a collected path.
                binary = "/etc/workloads/virtiofsd-${config.owner}";
              };
              defaultText = lib.literalExpression "<filesystem> element";
              description = ''
                The share's `<filesystem>` device, for `virsh attach-device`
                and `detach-device`; a runtime share's is also
                {file}`/etc/workloads/shares/<guest>/<tag>.xml`.
              '';
            };
          };
        };

      guestModule =
        { name, config, ... }:
        let
          windows = config.kind == "windows";
          trusted = config.trust == "trusted";
          # libvirt draws a random MAC at every define that omits one.
          macOf =
            nic:
            let
              hash = builtins.hashString "sha256" "${config.uuid}/${nic}";
            in
            "52:54:00:"
            + lib.concatMapStringsSep ":" (index: builtins.substring (2 * index) 2 hash) [
              0
              1
              2
            ];
          # vnet and macvtap names are libvirt's own and never kept.
          tapOf =
            nic: "vg-" + builtins.substring 0 12 (builtins.hashString "sha256" "${config.uuid}/${nic}/tap");
          networkOf =
            nic:
            networks.${config.interfaces.${nic}.network}
              or (throw "workloads.guests.${name}.interfaces.${nic}: no workloads.networks.${
                config.interfaces.${nic}.network
              }");
          derived =
            type: description: default: defaultText:
            lib.mkOption {
              inherit type default description;
              readOnly = true;
              defaultText = lib.literalExpression defaultText;
            };
        in
        {
          options = {
            uuid = lib.mkOption {
              type = uuidType;
              description = ''
                Identity of the guest: the reconciler finds the domain by this
                UUID, and its disks, NVRAM, TPM state, and MAC addresses derive
                from it. Generate it once and never change it.
              '';
            };

            ensure = lib.mkOption {
              type = types.enum [
                "present"
                "absent"
              ];
              default = "present";
              description = ''
                `absent` undefines a shut-off domain without snapshots or a
                managed save image and keeps its disks, NVRAM, and TPM state.
              '';
            };

            kind = lib.mkOption {
              type = types.enum [
                "windows"
                "nixos"
                "linux"
              ];
              description = "Guest operating system family; `windows` requires Secure Boot with enrolled keys and a TPM.";
            };

            trust = lib.mkOption {
              type = types.enum [
                "trusted"
                "untrusted"
              ];
              description = ''
                Trust class. Untrusted guests get no SPICE agent channel, so
                no clipboard, file transfer, or display resizing, unless
                `allowUntrustedClipboard` lets them have a clipboard.
              '';
            };

            memory = lib.mkOption {
              type = types.ints.positive;
              description = "Memory in MiB.";
            };

            vcpus = lib.mkOption {
              type = types.ints.positive;
              description = "Virtual CPUs, presented as cores of one socket.";
            };

            cpuset = lib.mkOption {
              type = types.nullOr (types.strMatching "[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*");
              default = null;
              description = "Host CPUs the guest's vCPUs and emulator threads run on, in libvirt cpuset syntax.";
            };

            firmware = {
              secureBoot = lib.mkOption {
                type = types.bool;
                default = windows;
                defaultText = lib.literalExpression ''kind == "windows"'';
                description = "Whether UEFI enforces Secure Boot; it also turns on SMM.";
              };

              enrolledKeys = lib.mkOption {
                type = types.bool;
                default = windows;
                defaultText = lib.literalExpression ''kind == "windows"'';
                description = "Whether the firmware ships the Microsoft Secure Boot keys.";
              };

              tpm = lib.mkOption {
                type = types.bool;
                default = windows;
                defaultText = lib.literalExpression ''kind == "windows"'';
                description = "Whether the guest gets an emulated TPM 2.0 with its state in the guest directory.";
              };
            };

            disks = lib.mkOption {
              type = types.attrsOf (types.submodule diskModule);
              default = { };
              description = ''
                Disk images under the guest directory, named `<disk>.qcow2`,
                attached and booted in name order. Names match
                `[a-z0-9][a-z0-9-]*`.
              '';
            };

            interfaces = lib.mkOption {
              type = types.attrsOf (types.submodule interfaceModule);
              default = { };
              description = "Network interfaces, attached in name order.";
            };

            display = lib.mkOption {
              type = types.enum [
                "spice"
                "headless"
              ];
              default = "spice";
              description = "`spice` adds a SPICE console on a unix socket; `headless` leaves only the serial console.";
            };

            clipboard = lib.mkOption {
              type = types.bool;
              default = trusted;
              defaultText = lib.literalExpression ''trust == "trusted"'';
              description = "Whether the SPICE console shares the clipboard with the guest.";
            };

            allowUntrustedClipboard = lib.mkOption {
              type = types.bool;
              default = false;
              description = ''
                Whether an untrusted guest may set `clipboard = true`, which
                gives it the SPICE agent channel. File transfer stays off.
              '';
            };

            fileTransfer = lib.mkOption {
              type = types.bool;
              default = trusted;
              defaultText = lib.literalExpression ''trust == "trusted"'';
              description = "Whether files dropped on the SPICE console are copied into the guest.";
            };

            guestAgent = lib.mkOption {
              type = types.bool;
              default = true;
              description = "Whether the guest gets the QEMU guest agent channel.";
            };

            usbRedirection = lib.mkOption {
              type = types.bool;
              default = false;
              description = ''
                Whether SPICE clients may redirect host USB devices into the
                guest. Any guest with it installs the setuid SPICE USB helper,
                which lets local users open USB devices.
              '';
            };

            shares = lib.mkOption {
              type = types.attrsOf (types.submodule shareModule);
              default = { };
              description = ''
                virtiofs shares keyed by their mount tag, which matches
                `[a-z0-9][a-z0-9-]*` and has at most 36 characters. Any
                enabled share gives the guest shared memfd memory. Untrusted
                guests get none.
              '';
            };

            install.media = lib.mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "`workloads.media` entries attached as read-only CD-ROMs, booted after the disks.";
            };

            install.images = lib.mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "`workloads.images` entries attached as read-only CD-ROMs after the media, never booted.";
            };

            autostart = lib.mkOption {
              type = types.bool;
              default = false;
              description = ''
                Whether libvirtd starts the guest with the daemon. The
                reconciler also starts it once, right after its first define.
              '';
            };

            extraDevicesXml = lib.mkOption {
              type = types.lines;
              default = "";
              description = "Raw XML appended to the domain's `<devices>`, validated with the rest of the domain.";
            };

            domainName = derived types.str "Name of the libvirt domain." name "<name>";

            stateDir =
              derived types.str "Directory holding the guest's disks, NVRAM, and TPM state."
                "/var/lib/workloads/guests/${config.uuid}"
                ''"/var/lib/workloads/guests/''${uuid}"'';

            nvramPath =
              derived types.str "UEFI variable store of the guest." "${config.stateDir}/nvram.fd"
                ''"''${stateDir}/nvram.fd"'';

            osDisk =
              derived types.str "Name of the disk the guest boots and provisioning treats as its OS disk."
                (
                  if config.disks == { } then
                    throw "workloads.guests.${name} has no disk"
                  else
                    lib.head (lib.attrNames config.disks)
                )
                "lib.head (lib.attrNames disks)";

            mac =
              derived (types.attrsOf types.str)
                "MAC address of each interface, derived from the UUID and the interface name."
                (lib.mapAttrs (nic: _: macOf nic) config.interfaces)
                "{ <nic> = \"52:54:00:...\"; }";

            tap =
              derived (types.attrsOf types.str)
                "Host-side tap device of each interface, derived from the UUID and the interface name."
                (lib.mapAttrs (nic: _: tapOf nic) config.interfaces)
                "{ <nic> = \"vg-<hash>\"; }";

            bridge = derived (types.attrsOf types.str) "Bridge each interface attaches to." (lib.mapAttrs (
              nic: _: (networkOf nic).bridge
            ) config.interfaces) "{ <nic> = workloads.networks.<network>.bridge; }";

            address =
              derived (types.attrsOf types.str) "IPv4 address the network reserves for each interface."
                (lib.mapAttrs (
                  nic: interface:
                  "${lib.removeSuffix ".0/24" (networkOf nic).subnet}.${toString interface.hostOffset}"
                ) config.interfaces)
                "{ <nic> = \"<network prefix>.<hostOffset>\"; }";

            hostnames =
              derived (types.listOf types.str)
                "Names and addresses the host reaches the guest by, as an SSH client matches them; empty without an interface."
                (lib.optionals (config.interfaces != { }) (
                  [
                    name
                    "${name}.vm"
                  ]
                  ++ lib.unique (lib.attrValues config.address)
                ))
                ''[ "<name>" "<name>.vm" <addresses> ]'';

            mounts =
              derived (types.attrsOf types.attrs)
                "Enabled shares with a mount point, keyed by tag, in the shape `workloads-guest-base` takes as `workloads.guest.shares`."
                (lib.mapAttrs (_: share: { inherit (share) mountPoint readOnly runtime; }) (
                  lib.filterAttrs (_: share: share.enable && share.mountPoint != null) config.shares
                ))
                "{ <tag> = { mountPoint; readOnly; runtime; }; }";
          };
        };
    in
    {
      options.workloads = {
        networks = lib.mkOption {
          type = types.attrsOf (types.submodule networkModule);
        };

        guests = lib.mkOption {
          type = types.attrsOf (types.submodule guestModule);
          default = { };
          description = ''
            libvirt guests on `qemu:///system`, each defined by its own
            `workloads-vm-guest-<name>` unit. Definitions apply at the
            guest's next cold boot. Names match `[a-z0-9][a-z0-9-]*`.
          '';
        };

        goldenDir = lib.mkOption {
          type = types.str;
          default = "/var/lib/workloads/golden";
          readOnly = true;
          description = "Directory holding each guest's golden copy under its UUID.";
        };

        images = lib.mkOption {
          type = types.attrsOf (types.submodule imageModule);
          default = { };
          description = "Nix-built disk images that seed guest disks, by runtime path.";
        };

        media = lib.mkOption {
          type = types.attrsOf (types.submodule mediaModule);
          default = { };
          description = ''
            Files staged as root-owned 0644 copies under
            {file}`/var/lib/workloads/media/<name>`, where QEMU can read them.
            Each run of `workloads-vm-media.service` resets an owner or mode
            libvirt changed and prunes staged files whose declaration is gone.
            Names match `[a-z0-9][a-z0-9._-]*`.
          '';
        };
      };
    };
in
{
  flake.nixosModules."workloads-vms" = optionsModule;
}
