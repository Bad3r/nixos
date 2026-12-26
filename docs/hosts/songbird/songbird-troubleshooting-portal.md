# Songbird troubleshooting: portal

- [songbird-troubleshooting.md](songbird-troubleshooting.md)

## /portal is missing after boot

A crash or power loss while `/portal` is mounted can leave its NTFS volume dirty, so the kernel `ntfs3` driver refuses it, and `nofail` on `/portal` in `modules/hosts/songbird/hardware-config.nix` lets boot continue anyway.

```sh
journalctl -b -u portal.mount
journalctl -b -k -g ntfs3
```

When the kernel log says `volume is dirty` or `failed to replay log file`, mount the volume read-only, which the driver still allows, and copy off anything important:

```sh
sudo mount -o ro /portal
```

Then unmount it, clear the flag, and mount it again.
`ntfsfix -d` discards the pending journal and repairs only basic errors, unlike `chkdsk`, so damage from the crash can remain.

```sh
sudo umount /portal
sudo ntfsfix -d /dev/disk/by-id/nvme-Samsung_SSD_970_PRO_512GB_S469NF0K509254D-part1
sudo systemctl start portal.mount
```

## Hibernation fails while /portal is open

`modules/hosts/songbird/hardware-config.nix` unmounts `/portal` before hibernating on purpose, and a process holding it open fails that unmount, so the transition aborts instead of corrupting the volume.

```sh
fuser -vm /portal
```

Close whatever holds `/portal` open, then retry the transition.
`modules/hosts/songbird/hardware-config.nix` attaches the guard to `systemd-hibernate`, `systemd-hybrid-sleep`, and `systemd-suspend-then-hibernate` only, so a plain `systemctl suspend` never reaches it.
