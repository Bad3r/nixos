# Blocked domains in DNS

On a host that sets `networking.blockedDomains`, systemd-resolved answers that the listed names and their subdomains do not exist.
A refused lookup sends nothing to the vendor, while [the connection block](blocked-domains.md) reads the name only after the connection has opened.
Both use the same list, and the connection block still covers programs that skip this one.

## How a lookup is refused

systemd-resolved asks every socket in `/run/systemd/resolve.hook/` before it looks a name up.
`blocked-domains-dns.socket` puts one there, and [a small script](../../modules/hosts/common/blocked-domains-dns.py) answers it.
The upstream resolver never sees a blocked name.

While the tunnel is up, warp-svc lists its own resolvers, `127.0.2.2` and `127.0.2.3`, in `/etc/resolv.conf`.
A program that reads that file instead of calling the system's lookup functions would skip systemd-resolved.
`blocked-domains-dns-redirect.service` sends such lookups from login users and Nix builds to systemd-resolved with an nftables rule.

## Turn it off

Until the next boot, switch, or restart of systemd-resolved:

```bash
sudo systemctl stop blocked-domains-dns.socket
```

For good, in the host's configuration:

```nix
networking.blockedDomainsDns.enable = false;
```

## When a part stops

- The script crashes: systemd starts it again, and new lookups wait until it is back.
- The script fails five times within a minute: systemd gives up and closes its socket, the redirect goes with it, and every name resolves again, blocked ones included.
- The script hangs without exiting: each lookup waits up to 30 seconds for it, then continues. Turning the block off ends the wait.
- systemd-resolved stops: the redirect goes with it, and programs use `/etc/resolv.conf` as they would without this module.

## What skips it

- The browsers that [`browser-gateway-doh.nix`](../../modules/hosts/common/browser-gateway-doh.nix) gives their own encrypted DNS, and any other program that brings its own.
- A program that asks a DNS server it chose itself, such as `dig @1.1.1.1`.
- A site's own name that is an alias of a blocked one, because the hook sees only the name that was asked for.
- System services that read `/etc/resolv.conf` themselves.
- Virtual machines and containers on workload networks, which ask WARP's resolver.

## See what was refused

```bash
journalctl -u blocked-domains-dns.service
```

## Test

```bash
nix build ".#checks.x86_64-linux.blocked-domains-dns"
```
