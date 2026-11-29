# Desktop streaming with Sunshine

Sunshine streams the active X11 desktop and PipeWire audio to Moonlight clients over the LAN, [Cloudflare Mesh](../apps/cloudflare/warp/README.md), and the `win11` workload link.
[sunshine.nix](../../modules/apps/sunshine.nix) configures the host service, firewall rules, and hardware encoder wiring.

## Security and encoding model

- Sunshine runs as a systemd user service bound to the active graphical session, after PipeWire PulseAudio starts.
- Stream encryption is mandatory for every LAN and WAN client, and UPnP stays disabled.
- The Web UI opens on the Cloudflare Mesh interface with LAN-scoped origins, and stays closed on external interfaces.
- Firewall rules admit client TCP and UDP ports only from the LAN ranges, the Cloudflare Mesh interface, and declared workload links.
- Packet sizing avoids fragmentation across the WARP tunnel and workload bridge MTUs.
- When a host sets `intelEncodeDevice`, Sunshine captures X11 and encodes on the Intel iGPU through VA-API, keeping NVENC off the discrete GPU.
- Sunshine probes and advertises H.265 (HEVC), AV1, and H.264 so each Moonlight client negotiates its best supported codec.

## Initial host setup

Precondition: the host switched into a generation enabling `sunshine` and the user desktop session is running.

1. Confirm the user service is active:

   ```sh
   systemctl --user status sunshine.service
   ```

2. Open `https://localhost:47990` in a browser on the host and set the administrator username and password, or set them from a terminal:

   ```sh
   sunshine --creds <user> <password>
   systemctl --user restart sunshine.service
   ```

Verification: `systemctl --user is-active sunshine.service` prints `active`, and signing in at `https://localhost:47990` shows the Sunshine dashboard.

## Pair a Moonlight client

Precondition: the client runs [Moonlight on Windows](moonlight-windows.md) or [moonlight-qt.nix](../../modules/apps/moonlight-qt.nix) on the LAN, Mesh, or `win11` guest.

1. Read the host address to enter in Moonlight:

   ```sh
   getent hosts songbird.internal
   ```

   Inside the `win11` guest, connect to the `desktop` workload network gateway instead of the Mesh address.

2. Add the host in Moonlight, start pairing to display a four-digit PIN, and enter that PIN in the Web UI at `https://localhost:47990/pin`.

Verification: the paired client appears under PIN Pairing in the Web UI and opens the desktop stream.

## Troubleshooting

### Moonlight cannot connect after reboot

Cause: Sunshine starts with the user's X11 session, so the service is inactive while the host sits at LightDM.
Log in locally or unlock the session over [RustDesk](rustdesk.md) first:

```sh
systemctl --user status sunshine.service
```

Fix: sign in to the X11 session once; an active session locked with `i3lock` keeps Sunshine running.

### Client connection times out over Cloudflare Mesh

Cause: WARP is disconnected on either peer, or a Zero Trust Gateway L4 rule drops the client's traffic to the host Mesh address.
Check the tunnel and local firewall on the host:

```sh
warp-cli --accept-tos status
sudo nft list ruleset | grep 47989
```

Fix: reconnect WARP on both devices, or allow the host's Mesh address and Sunshine client ports in Cloudflare Zero Trust Gateway ahead of any catch-all Mesh block rule.

### Hardware encoding falls back or fails

Cause: the Intel iGPU render node is unreadable or the VA-API environment points at the wrong driver.
Verify the render node and VA-API encode entrypoints on the host:

```sh
journalctl --user -u sunshine.service -n 50 --no-pager
LIBVA_DRIVER_NAME=iHD vainfo --display drm --device /dev/dri/by-path/pci-0000:00:02.0-render | grep VAEntrypointEnc
```

Fix: confirm the user holds `render` group membership and `intelEncodeDevice` matches the host's iGPU render node.

[Sunshine documentation](https://docs.lizardbyte.dev/projects/sunshine/latest/)
