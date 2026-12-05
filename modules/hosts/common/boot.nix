{
  flake.nixosModules.hosts-common.imports = [
    (
      { lib, pkgs, ... }:
      {
        boot = {
          # linux-zen: low-latency desktop kernel, prebuilt in cache.nixos.org.
          kernelPackages = lib.mkDefault pkgs.linuxPackages_zen;

          tmp.useTmpfs = true;
          tmp.tmpfsSize = "90%";

          initrd.availableKernelModules = [
            "xhci_pci"
            "ahci"
            "nvme"
            "thunderbolt"
            "usbhid"
            "uas"
            "usb_storage"
            "sd_mod"
            "sdhci_pci"
          ];

          kernelModules = [
            "kvm-intel" # Intel VT-x virtualization
            "coretemp" # CPU temperature monitoring
            "ntsync" # NT sync primitives for Wine and Proton; no devname alias autoloads it
          ];

          # Windows guests fault on MSRs KVM does not emulate (GPU-Z, anti-cheat, nested Hyper-V).
          extraModprobeConfig = "options kvm ignore_msrs=1 report_ignored_msrs=0";

          # Loader skeleton; each host sets
          # boot.loader.systemd-boot.configurationLimit in hardware-config.nix.
          loader = {
            systemd-boot = {
              enable = true;
              editor = false;
              consoleMode = "auto";
              memtest86.enable = true;
            };
            efi.canTouchEfiVariables = true;
          };

          # Panic logs go to UEFI variables and land in /var/lib/systemd/pstore;
          # kdump cannot unlock the Argon2 root inside a small crash kernel.
          kernelParams = [
            "efi_pstore.pstore_disable=0"
            "softlockup_panic=1"
            "panic=10"
          ];

          # Increase kernel log verbosity and allow magic SysRq for crash triage
          kernel.sysctl = {
            "kernel.printk" = "7 4 1 7";
            "kernel.sysrq" = 1;
            "kernel.dmesg_restrict" = 0; # Allow dmesg without sudo
          };
        };
      }
    )
  ];
}
