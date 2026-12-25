# Cloudflare WARP on the fleet

`modules/apps/cloudflare-warp/nixos.nix` enrolls a host into the Zero Trust team with a per-host Access service token and runs `warp-svc` as a managed client.
No browser login happens on the host: sops-nix renders the team name, the token, and the mode into the managed deployment file `mdm.xml` from `secrets/cloudflare-warp.yaml`.

## Behavior

- `programs.cloudflare-warp.extended.enable` opts a host in through its `apps-enable.nix` override; the common baseline leaves it off.
- The host enrolls only when its registry entry sets `sopsRuntimeReady` and the secret file exists; otherwise the switch warns and installs only `warp-cli` and `warp-diag` for diagnosis.
- The rendered `mdm.xml` stays under `/run/secrets`, a tmpfs, and reaches the WARP state directory as a read-only bind mount, so the token never lands on disk.
  `warp-svc` opens its policy file without following symlinks, which rules out a link into `/run/secrets`.
- A changed token or mode restarts `warp-svc` through the template's restart hook.
- The client starts Connected after install and after every boot; a manual `warp-cli disconnect` holds until the next boot.
- In `warp` mode systemd-resolved sends every lookup to the client's local DNS proxy while the `CloudflareWARP` tunnel exists, and to the link servers once it is gone.
  With `services.resolved.enable` off, `cloudflare-warp-dns.service` does not exist and the host resolves through the `/etc/resolv.conf` that `warp-svc` writes.
- The tunnel protocol comes from the host's device profile, not from the module, and `warp-cli --accept-tos settings` prints it.
- The upstream inbound UDP opening stays off, since the client only dials out.

## Mode per host

The mode is set in `modules/hosts/<host>/cloudflare-warp.nix`, and the host's device profile in the dashboard carries the same mode, matched on the host's service token.
Cloudflare spells Traffic-only mode three ways: `tunnelonly` as the `service_mode` value in `mdm.xml`, `warp_tunnel_only` in the device-profile API, and `tunnel_only` in `warp-cli mode`.

## Reaching hosts over Cloudflare Mesh

Enrolled devices get an account-assigned Mesh address and reach each other directly.
The shared firewall in `modules/hosts/common/firewall.nix` opens SSH and the host's declared developer port ranges on the `CloudflareWARP` interface.
Every device on Mesh is enrolled by the same owner as the hosts, so Mesh counts as a local network: a service opened on every interface, through `openFirewall` or the global `networking.firewall` port lists, answers on Mesh as it does on the LAN.
The interface is the scope: every device enrolled in the team reaches those ranges over Mesh, and only Gateway policies on the Cloudflare side narrow that.

### Names

A host with an address stored under `mesh.hosts.<host>` in the encrypted `secrets/cloudflare-warp.yaml` sets `cloudflareWarpMeshAddressReady = true` in `modules/hosts/<host>/policy.nix`.
On a host that runs WARP, sops-nix renders those values into `/etc/hosts` as `<host>.internal` entries.
`.internal` is reserved for private use, so public DNS never resolves a name missing from `/etc/hosts`.
The addresses stay out of the public source and the Nix store; they exist as plaintext only in the deployed runtime file.

The `/etc/hosts` entry gives NSS clients such as `ping`, `getent`, and SSH the same name without sending `.internal` to Gateway or link DNS.
It is a host-local mapping rather than an authoritative DNS record, so direct DNS clients such as `dig` do not use it and other enrolled devices do not inherit it.
The aliases route directly to the recorded IPv4 Mesh addresses and do not use Cloudflare hostname routes.
Nix evaluation cannot inspect encrypted values, so the deployment runbook checks the rendered mapping and the direct route after every address change.

`ping` between devices needs the ICMP proxy, enabled under Traffic policies, Traffic settings in the dashboard.

### SSH keys

`modules/networking/ssh-hosts.nix` renders `~/.ssh/hosts/<host>.internal` without a build-time `HostName`, and `modules/hosts/common/ssh-known-hosts.nix` pins that name to the fleet host key.
The `.internal` aliases select the dedicated 1Password-backed fleet SSH key.
Every fleet host authorizes that key and disables password and keyboard-interactive SSH authentication.
The client does not forward the 1Password agent to the remote host.

`github.com` selects the separate 1Password key used for Git signing and GitHub SSH authentication.
GitHub stores that same key in both roles, as [its documentation requires](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/adding-a-new-ssh-key-to-your-github-account).

## Coexistence

- ProtonVPN stays installed for manual use, with its NetworkManager autoconnect turned off before the first switch as [deployment.md](deployment.md) shows, since two default-route tunnels cannot share a host.
  Bring ProtonVPN down before relying on WARP, and the other way round.
- Tailscale is off in the common baseline; a host that opts back in keeps the `tailscale0` firewall rule and the `primary` alias mechanism in `modules/apps/tailscale.nix`.
- IPv6 is disabled at the kernel on every host, so WARP carries IPv4 only here; the client can still log an IPv6 error against that disabled parameter (see [troubleshooting.md](troubleshooting.md)).

## Checking for DNS leaks

`dnsleak` looks up a name through systemd-resolved, uncached, that answers with the address of the resolver that asked for it.
It reaches a verdict only when that address and systemd-resolved's routing agree.

| Exit | Verdict        | Evidence                                                                                                          |
| ---- | -------------- | ----------------------------------------------------------------------------------------------------------------- |
| 0    | no leak seen   | WARP is on, every name is routed to its proxy, and a Cloudflare address asked                                     |
| 2    | leak           | WARP is on, names can bypass its proxy, and the address that asked is outside Cloudflare's published ranges       |
| 1    | could not tell | WARP is off, a link takes some domains, a probe failed or answered oddly, or the routing and the address disagree |

A Cloudflare address does not identify Gateway: 1.1.1.1 asks from the same ranges, and only the Gateway DNS log shows that Gateway handled a query.
The check covers public names looked up through systemd-resolved.
Browsers with their own DoH, the qBittorrent namespace, VMs, and programs that read `/etc/resolv.conf` themselves are out of its scope.

Akamai sees the resolver's address, and Cloudflare sees the address the host leaves from when `dnsleak` fetches `cdn-cgi/trace` and `ips-v4` from `www.cloudflare.com`.

## Secrets

`secrets/cloudflare-warp.yaml` holds `organization`, each `mesh.hosts.<host>` address, and one token section per host named after its `networking.hostName`.
The `.example` file beside it in the secrets repository shows the shape.
The team name, Mesh host addresses, and tokens remain encrypted in the repository.
The Mesh range itself is public: `meshRange` in `modules/apps/cloudflare-warp/nixos.nix` sits between the two CGNAT excludes.

## Pages

- [Deployment](deployment.md): Cloudflare objects, the sops payload, host enrollment, Mesh address changes, token rotation.
- [Troubleshooting](troubleshooting.md): symptoms with cause, diagnostic, and fix.
- [warp-devices](devices.md): list devices with status and addresses, and one device's report history.

Source: [Cloudflare One client on Linux](https://developers.cloudflare.com/cloudflare-one/team-and-resources/devices/cloudflare-one-client/).
