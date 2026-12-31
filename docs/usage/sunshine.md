# Desktop streaming with Sunshine

Sunshine streams the active X11 desktop and PipeWire audio to Moonlight clients over the LAN, [Cloudflare Mesh](../apps/cloudflare/warp/README.md), and the `win11` workload link.
[sunshine.nix](../../modules/apps/sunshine.nix) configures the host service, firewall rules, and hardware encoder wiring.

## Security and encoding model

- Sunshine runs as a systemd user service bound to the active graphical session, after PipeWire PulseAudio starts.
- Stream encryption is mandatory for every LAN and WAN client, and UPnP stays disabled.
- The Web UI opens on the Cloudflare Mesh interface with LAN-scoped origins, and stays closed on external interfaces.
- Firewall rules admit client TCP and UDP ports only from the LAN ranges, the Cloudflare Mesh interface, and declared workload links.
- Packet sizing avoids fragmentation across the WARP tunnel and workload bridge MTUs.
- When a host enables `useIntelVaapi`, Sunshine captures X11 and encodes on the Intel iGPU through VA-API, keeping NVENC off the discrete GPU.
- Sunshine probes and advertises H.265 (HEVC), AV1, and H.264 so each Moonlight client negotiates its best supported codec.
- [sunshine-client-last-seen.patch](../../modules/apps/sunshine-client-last-seen.patch) makes Sunshine record each client's last pairing, launch, resume, or stream end as `last_seen`, reported with the certificate's `cert_sha256` in `/api/clients/list`.
- With `idleUnpair` enabled, Sunshine unpairs a client after `guestTimeout` without a stream, or after `trustedTimeout` when `trustedClientsFile` lists its certificate fingerprint.
- Sunshine checks each client as it connects and sweeps once a minute; active streams stay paired.
- Offline time counts toward expiry for idle clients.
  If a crash leaves a stream open on disk, its idle interval starts at recovery because the disconnect time is unknown.
  A client without a saved open-stream marker keeps its recorded deadline, even if storage failed during playback.
- Re-pairing replaces the earlier record or unfinished request of the same certificate; Moonlight shows error 410 for the replaced request when the new pairing ends, even if it succeeds.
- Error 409 means another certificate holds that client ID, for up to five minutes.
- Trust follows the certificate of a Moonlight install, so a re-paired client stays trusted, while a reinstalled Moonlight needs its new fingerprint listed.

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

## Configure idle unpairing

Precondition: the host has its SOPS keys and runs the patched Sunshine with idle unpairing disabled.
Idle unpairing starts on the first switch after the `sunshine.yaml` secret exists, so list every client to keep before that switch.

1. Print the certificate fingerprint of each paired client:

   ```sh
   jq -c '.root.named_devices[] | [.name, .cert]' ~/.config/sunshine/sunshine_state.json |
     while read -r device; do
       printf '%s ' "$(jq -r '.[0]' <<<"$device")"
       jq -r '.[1]' <<<"$device" | openssl x509 -noout -fingerprint -sha256
     done
   ```

2. From the repository root, run `sops secrets/sunshine.yaml` and enter one fingerprint per trusted client.
   Copy only the digest or the portion starting with `sha256 Fingerprint=`.
   For guest-only access, set `trusted_clients: ""`.
   Every pairing then uses the guest timeout.
   If names repeat, stream only from the intended device and run the verification command twice, several seconds apart.
   Use the fingerprint from the entry whose `last_seen` advances.

   ```yaml
   trusted_clients: |
     <fingerprint>
   ```

3. Read back the fingerprints and compare each digest with the intended client's certificate from step 1:

   ```sh
   sops decrypt --extract '["trusted_clients"]' secrets/sunshine.yaml
   ```

4. Correct any mismatch before committing the secret, updating the submodule pointer, and switching the host.

Verification: sign in with the Web UI administrator's username and check that every intended client reports `true` beside its fingerprint.

```sh
curl -fsk --user '<admin-username>' https://localhost:47990/api/clients/list |
  jq -r '.named_certs[] | [.name, .cert_sha256, .last_seen, .trusted] | @tsv'
```

## Troubleshooting

### Moonlight cannot connect after reboot

Cause: Sunshine starts with the user's X11 session, so the service is inactive while the host sits at LightDM.
Log in locally first:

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

Fix: reconnect WARP on both devices. If the host's WARP was disconnected when Sunshine started, also restart Sunshine with `systemctl --user restart sunshine.service`, or its Web UI rejects changes at the Mesh address, such as a pairing PIN. With a Gateway rule, allow the host's Mesh address and Sunshine client ports in Cloudflare Zero Trust Gateway ahead of any catch-all Mesh block rule.

### Hardware encoding falls back or fails

Cause: the Intel iGPU render node is unreadable or the VA-API environment points at the wrong driver.
Verify the render node and VA-API encode entrypoints on the host:

```sh
journalctl --user -u sunshine.service -n 50 --no-pager
LIBVA_DRIVER_NAME=iHD vainfo --display drm --device /dev/dri/by-path/pci-0000:00:02.0-render | grep VAEntrypointEnc
```

Fix: confirm the user holds `render` group membership and `gpu.intel.vaapi.device` matches the host's iGPU render node.

### Clients stay paired past their timeout

Cause: Sunshine cannot read the trusted fingerprint file or finds a line that is no SHA-256 fingerprint, and pauses idle unpairing.
Read the reason:

```sh
journalctl --user -u sunshine.service -b | grep 'Idle unpairing paused'
```

Fix: correct `trusted_clients` with `sops secrets/sunshine.yaml` and switch; Sunshine rereads the file on its next check.

[Sunshine documentation](https://docs.lizardbyte.dev/projects/sunshine/latest/)
