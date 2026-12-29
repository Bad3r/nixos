# Songbird configuration

Songbird takes the hosts-common baseline through its registry entry in [registry.nix](../../../modules/hosts/common/registry.nix); only non-obvious operational deviations follow.

## Boot and kernel

- The CachyOS kernel replaces the common zen kernel and is built locally with its NVIDIA module, so a kernel bump costs a local build: [cachyos-kernel.nix](../../../modules/hosts/songbird/cachyos-kernel.nix).
- Hibernation resumes through the LUKS swap mapping: [hardware-config.nix](../../../modules/hosts/songbird/hardware-config.nix).
- Intel microcode updates are pinned on, since the shared Intel CPU profile would otherwise derive them from the redistributable-firmware switch: [hardware-config.nix](../../../modules/hosts/songbird/hardware-config.nix).
- The NPU at `0000:00:0b.0` gets its intel_vpu firmware and Level Zero driver, as `nixos-generate-config` reports for this CPU: [hardware-config.nix](../../../modules/hosts/songbird/hardware-config.nix).

## GPU

- The NVIDIA driver runs its open kernel modules, since Blackwell is supported only by them: [nvidia-gpu.nix](../../../modules/hosts/songbird/nvidia-gpu.nix).
- Apps that decode through Vulkan on the iGPU see only the Intel Vulkan driver, since FFmpeg and Gecko would otherwise pick the RTX 5080: [intel-vulkan-decode.nix](../../../modules/hosts/common/intel-vulkan-decode.nix).
- libva carries the iGPU's driver beside nvidia-vaapi-driver, so an app can select the iGPU in its own wrapper while the session stays on NVDEC: [nvidia-gpu.nix](../../../modules/hosts/songbird/nvidia-gpu.nix).
- X treats the monitor's DisplayPort connector as always connected with a stored EDID, so the screen survives the panel leaving the bus in standby and Sunshine keeps a screen to share: [monitor-edid.nix](../../../modules/hosts/songbird/monitor-edid.nix).
- The monitor advertises a low refresh rate as preferred. The i3 display handler selects the highest advertised rate at the preferred resolution on startup and reconnect: [services.nix](../../../modules/apps/i3wm/services.nix).
- Sunshine encodes desktop streams on the RTX 5080 through NVENC, avoiding cross-GPU copies from DP-4 and Intel iHD VA-API rate-control shimmer: [sunshine.nix](../../../modules/hosts/songbird/sunshine.nix).
- Firefox and LibreWolf decode video on the iGPU through Vulkan, since Gecko cannot import tiled VA-API frames from the iGPU into the NVIDIA compositor: [\_gecko-mk-profile.nix](../../../modules/browsers/_gecko-mk-profile.nix). Until Home Manager writes the per-user Vulkan loader file, Vulkan apps these browsers launch see only the iGPU.
- llama.cpp transcribes files and live dictation on the iGPU through Vulkan with only the Intel Vulkan driver loaded, keeping speech-to-text off the RTX 5080 that runs the chat models: [llama-cpp.nix](../../../modules/apps/llama-cpp.nix).
- mpv decodes on the iGPU through Vulkan, falling back to VA-API, since zero-copy decode would run on the X screen's RTX 5080: [mpv.nix](../../../modules/hosts/songbird/mpv.nix).
- mpv keeps the OpenGL backend under vo=gpu-next, since the Vulkan backend deadlocked the GPU on rapid playlist switching: [mpv.nix](../../../modules/hosts/songbird/mpv.nix).
- The cache-root policy excludes songbird's NVIDIA kernel module from the binary cache, since it builds from source with no configured substituter: [policy.nix](../../../modules/hosts/songbird/policy.nix).

## Storage

- The optional LUKS `/data` volume reuses the cached root passphrase, and its unlock is bounded so an absent device or unanswered prompt cannot block root: [hardware-config.nix](../../../modules/hosts/songbird/hardware-config.nix).
- The LUKS2 `vault76` volume on disk W opens only on demand, through an enrolled YubiKey (FIDO2 PIN and touch) or its passphrase, and no keyfile on root unlocks it: [vault76.nix](../../../modules/hosts/songbird/vault76.nix).
- `vault76` keeps no snapshots, and its `discard` mount option trims a deleted file's blocks at once: [vault76.nix](../../../modules/hosts/songbird/vault76.nix).
- `vault76 unlock` and `lock` open and close the volume, `wipe` erases it for good, and `vault76-autolock.service` locks it after 90 minutes without a read or write, with a desktop notice a minute ahead, and ends the processes that still hold it: [vault76.nix](../../../modules/hosts/songbird/vault76.nix).
- `vault76` locks before hibernation, since a hibernation image of an open volume would keep its key behind root's passphrase alone: [vault76.nix](../../../modules/hosts/songbird/vault76.nix).
- The `/portal` volume mounts through the ntfs3 driver, added to the supported filesystems, with nofail, Windows-safe names, and owner-only masks: [hardware-config.nix](../../../modules/hosts/songbird/hardware-config.nix).
- `/portal` unmounts before hibernation and remounts after resume, since an image written with the volume mounted can corrupt it on resume: [hardware-config.nix](../../../modules/hosts/songbird/hardware-config.nix).

## Network

- Private SSH aliases and their 1Password public identity render through user SOPS, keeping connection details encrypted: [ssh-private-host.nix](../../../modules/hosts/songbird/ssh-private-host.nix).
- Workload guests take a dedicated SOPS-held login key with `IdentityAgent none`, so SSH into them never waits on 1Password: [ssh-workloads.nix](../../../modules/hosts/songbird/ssh-workloads.nix).
- Per-NIC and Wi-Fi `.link` units displace the default link policy so no MAC-derived altname exposes the factory address, and they pin no name, so eth0 and eth1 stay under kernel enumeration: [networking.nix](../../../modules/hosts/songbird/networking.nix).
- The kernel keeps `AF_INET6` for loopback, so local workloads can use `::1`, while sysctls and an nftables table block off-box IPv6: [networking.nix](../../../modules/hosts/songbird/networking.nix).
- A TCP range for local dev servers opens to LAN sources and on the Cloudflare Mesh interface, since Mesh counts as a local network: [policy.nix](../../../modules/hosts/songbird/policy.nix).
- qBittorrent runs as a service inside the `torrent` network namespace, whose only route is a Proton VPN WireGuard tunnel, so a dropped tunnel leaves it no other way out: [qbittorrent.nix](../../../modules/hosts/songbird/qbittorrent.nix).
- That service runs as the `qbittorrent` system user, so an abused Web UI reaches only the profile and the save roots: [qbittorrent.nix](../../../modules/hosts/songbird/qbittorrent.nix).
- ACLs on every tree in `saveRoots` let the service write any folder under it while the owner keeps full access: [qbittorrent.nix](../../../modules/hosts/songbird/qbittorrent.nix).
- Every path but the store is noexec inside the service, so nothing it downloads or writes can run: [qbittorrent.nix](../../../modules/hosts/songbird/qbittorrent.nix).
- A renewal unit inside that namespace keeps Proton's NAT-PMP mapping alive and pushes the mapped port into the running session, since Proton assigns the port per tunnel session: [qbittorrent.nix](../../../modules/hosts/songbird/qbittorrent.nix).
- LAN and Mesh clients reach the Web UI through a socket proxy into the namespace and must sign in: [qbittorrent.nix](../../../modules/hosts/songbird/qbittorrent.nix).
- Songbird's own loopback and the port renewal unit connect from an address that needs no login, so magnet links open without one: [qbittorrent.nix](../../../modules/hosts/songbird/qbittorrent.nix).
- The Web UI port opens to LAN sources and on the Mesh interface through rules of its own, apart from the dev range: [qbittorrent.nix](../../../modules/hosts/songbird/qbittorrent.nix).
- The `qbittorrent-webui` handler takes magnet links and `.torrent` files in place of the Qt client: [qbittorrent-webui.nix](../../../modules/hosts/songbird/qbittorrent-webui.nix).
- The service serves a patched copy of its stock Web UI, so a link opens straight in the add dialog: [qbittorrent-webui.nix](../../../modules/hosts/songbird/qbittorrent-webui.nix).
- A duplicate already in the transfer list gets a prompt to merge trackers, as the desktop client does: [qbittorrent-webui.nix](../../../modules/hosts/songbird/qbittorrent-webui.nix).
- The handler's tab closes once its add dialogs finish: [qbittorrent-webui.nix](../../../modules/hosts/songbird/qbittorrent-webui.nix).
- The Web UI takes the desktop's Stylix colors, with Primer Octicons for its icons and a matching tab icon: [qbittorrent-webui.nix](../../../modules/hosts/songbird/qbittorrent-webui.nix).
- The Proton endpoint stays inside the WARP tunnel and `wg-torrent` carries an MTU sized for it, because the ISP drops a WireGuard flow it can see: [qbittorrent.nix](../../../modules/hosts/songbird/qbittorrent.nix).
- virt-manager guests land on a declared `default` workload network that replaces libvirt's stock one, leaves only through WARP, and isolates guests from each other: [workloads.nix](../../../modules/hosts/songbird/workloads.nix).
- Declared trusted guests share a `desktop` workload network that leaves only through WARP: [workloads.nix](../../../modules/hosts/songbird/workloads.nix).

## Services

- With `sambaEnable` set, a Samba media share renders from a host secret and starts only on demand; the firewall opens its ports to the LAN and Cloudflare Mesh, and Samba's own `hosts allow` and `hosts deny` pair admits only those clients and loopback: [services.nix](../../../modules/hosts/songbird/services.nix).
- Samba WSDD then runs beside it and answers WS-Discovery on the LAN: [services.nix](../../../modules/hosts/songbird/services.nix).
- Sunshine streams the X11 session to Moonlight clients on the LAN, the Mesh interface, and the `win11` guest workload link while exposing its Web UI on the Mesh interface: [sunshine.nix](../../../modules/apps/sunshine.nix), [workloads.nix](../../../modules/hosts/songbird/workloads.nix).
- Sunshine unpairs idle clients once the `sunshine.yaml` secret lists the trusted client certificate fingerprints, so a guest needs a new PIN after its timeout: [sunshine.nix](../../../modules/hosts/songbird/sunshine.nix).
- cloudflared runs as a tunnel service, beyond the CLI package the baseline installs: [services.nix](../../../modules/hosts/songbird/services.nix).
- llama.cpp serves local models from a system service that starts at boot, listening on every interface with its port open to the LAN and the Mesh, since every model request needs the sops API key: [services.nix](../../../modules/hosts/songbird/services.nix).
- LiteRT-LM serves Gemma 4 from a socket-activated service on loopback, since its server has no API key and holds its VRAM for as long as it runs: [litert-lm.nix](../../../modules/apps/litert-lm.nix).
- paperless-ngx serves its web UI on every interface with its port open to the LAN and the Mesh, behind its own login: [services.nix](../../../modules/hosts/songbird/services.nix).
- Its web and task-queue units, Tika, and Gotenberg pass IP traffic only to and from loopback, the web UI adding the LAN and Mesh ranges, so a compromised document parser reaches nothing outside the host: [paperless.nix](../../../modules/apps/paperless.nix).
- Its database and indexes stay on the root disk, while documents, the inbox, and the nightly export live under `/data/paperless`, so its units require the `/data` mount: [services.nix](../../../modules/hosts/songbird/services.nix).
- An ACL gives the owner alone write access to the inbox, and its default entries let paperless read whatever the owner creates there: [services.nix](../../../modules/hosts/songbird/services.nix).
- The nightly export joins the `r2-restic` backup paths, and an ACL lets the owner, as whom the backup runs, read the exported files: [services.nix](../../../modules/hosts/songbird/services.nix).
- Cloudflare WARP enrolls with the host's service token in `warp` mode, so systemd-resolved sends every lookup to the WARP resolver while its tunnel is up: [cloudflare-warp.nix](../../../modules/hosts/songbird/cloudflare-warp.nix).
- thermald stays off, since a desktop K-SKU under an AIO with BIOS Q-Fan curves gives it no platform to manage: [services.nix](../../../modules/hosts/songbird/services.nix).
- fwupd is enabled, since LVFS covers firmware updates for the NVMe drives and USB peripherals: [support.nix](../../../modules/hosts/songbird/support.nix).
- The power profile is forced to performance at boot and reasserted after resume through power-profiles-daemon, which drives the intel_pstate energy-performance preference: [services.nix](../../../modules/hosts/songbird/services.nix).
- R2 sync units wait on the `/data` provisioning unit and run only while that volume stays mounted: [r2-runtime.nix](../../../modules/hosts/songbird/r2-runtime.nix).
- User timers run `git maintenance` on this repository and on the nixpkgs and llm-agents.nix fork clones, clear maintenance locks that no process holds, never delete unreachable commits or records of missing worktrees, and fail while `/data` is unmounted, since `git for-each-repo` rejects a missing path: [git-maintenance.nix](../../../modules/hosts/songbird/git-maintenance.nix).
- `data-ownership.service` chowns `/data` to the owner, gated on the mount point rather than requiring it, so an absent volume leaves it inactive instead of failed and a hand mount has to start it explicitly: [hardware-config.nix](../../../modules/hosts/songbird/hardware-config.nix).
- `qbittorrent-data-acl.service` sets the save root ACLs under `/data` behind the same gate, since nothing orders the boot-time tmpfiles run after the mount: [qbittorrent.nix](../../../modules/hosts/songbird/qbittorrent.nix).
- The power key locks the session and resume relocks it, since this desktop chassis has no lid switch to handle: [services.nix](../../../modules/hosts/songbird/services.nix).
- Bluetooth turns on the kernel's experimental features for BLE battery reporting, on top of the controller the baseline enables: [hardware-config.nix](../../../modules/hosts/songbird/hardware-config.nix).
- bolt authorizes Thunderbolt 4 and USB4 devices on the two rear ports: [hardware-config.nix](../../../modules/hosts/songbird/hardware-config.nix).

## Policy

- The sops and R2 readiness gates turn on, unlocking secret-backed features once the age identity is installed: [policy.nix](../../../modules/hosts/songbird/policy.nix).
