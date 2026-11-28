# NixOS RDP host

Each NixOS host shares its live X11 console (`:0`), including LightDM and `i3lock`, through `xrdp` over the [Cloudflare Mesh](../cloudflare/warp/README.md).
[nixos.nix](../../../modules/apps/xrdp/nixos.nix) runs the TLS-enforced RDP listener, PAM login, and private `x0vncserver` Unix socket bridge.
[home.nix](../../../modules/apps/xrdp/home.nix) runs `xrdp-chansrv` for clipboard and drive redirection alongside `pipewire-module-xrdp` for audio.

## Security model

- `xrdp` opens its port only on the Cloudflare Mesh interface, and systemd network rules restrict it to loopback and the Mesh range.
- `xrdp` stays off until the host is enrolled in Cloudflare WARP.
- `x0vncserver` binds only a group-restricted Unix socket with no TCP listener.
- `x0vncserver` captures `:0` through the X11 MIT-SHM backend in system memory, avoiding cross-GPU memory transfers when discrete and integrated graphics handle rendering and encoding separately.
- An `nftables` mangle table (`inet xrdp-mss`) clamps TCP MSS in both directions on the Mesh interface so RDP packets stay within the configured packet-size budget without fragmentation across constrained network layers.
- Authentication requires a Linux account in the `xrdp-users` group; root login and empty passwords are disabled.
- `xrdp-tls-cert` generates a per-host self-signed certificate for `<host>.internal` on first start.

## Connect from Windows 11

Precondition: the Windows device is connected to the Zero Trust team and reaches `<host>.internal` or its Mesh IP over WARP.

1. Open Remote Desktop Connection (`mstsc.exe`) from the Start menu.

2. Enter `<host>.internal` (or the host's Mesh IP if local DNS does not resolve `.internal`) as the computer name.

3. Expand **Show Options**, open **Local Resources**, and enable **Clipboard**, **Printers** if needed, and **More > Drives** for file transfer.

4. Under **Remote audio > Settings**, keep **Play on this computer** selected, then open **Display** and keep full screen or select a size.

5. Click **Connect**, accept the `<host>.internal` certificate prompt on first connection, and sign in with the host's Linux username and password.

6. On a smaller laptop screen, right-click the `mstsc.exe` title bar and enable **Smart sizing** to scale the host's desktop to fit the window.

Verification: the live `:0` desktop or LightDM login screen appears, and Windows clipboard text pastes into X11 applications.

## Connect from NixOS

Precondition: the client host reaches `<host>.internal` over WARP.

1. Open Remmina or run `xfreerdp` from a terminal:

   ```sh
   xfreerdp /v:<host>.internal /u:<user> +clipboard /sound /drive:home,/home/<user>
   ```

2. Trust the `<host>.internal` certificate fingerprint on first connection and enter the Linux password at the prompt.

Verification: the remote desktop opens with clipboard and drive redirection active in `~/thinclient_drives`.

## Troubleshooting

### Clipboard or drive redirection missing after connecting

Cause: `xrdp-chansrv` runs inside the owner's i3 user session, so it is absent at the LightDM greeter before sign-in.
Sign in to the desktop session, or restart the channel server inside the session:

```sh
systemctl --user restart xrdp-chansrv.service
```

### Audio plays on host speakers instead of the RDP client

Cause: `pipewire-module-xrdp` registers `xrdp-sink` at low session priority so local audio stays the default when no RDP client is connected.
Open `pwvucontrol` (or `pavucontrol`) during the RDP session and switch output streams or the default sink to **RDP Audio**.

### Certificate mismatch warning in mstsc.exe

Cause: `/var/lib/xrdp/cert.pem` was regenerated after a host reinstall or certificate rotation.
Verify the active fingerprint on the host before accepting the new certificate on Windows:

```sh
sudo openssl x509 -in /var/lib/xrdp/cert.pem -noout -fingerprint -sha256 -subject
```

### Black screen or stale console bridge

Cause: the X11 server restarted without `xrdp-console-vnc` reattaching to `:0`.
Restart the console bridge on the host:

```sh
sudo systemctl restart xrdp-console-vnc.service
```

xrdp documentation: <https://github.com/neutrinolabs/xrdp/wiki>
