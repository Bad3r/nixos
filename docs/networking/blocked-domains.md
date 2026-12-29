# Blocked domains

`networking.blockedDomains` keeps every program on a host from opening a TLS, HTTP, or port 443 QUIC connection to the listed domains.
The option lives in [the shared module](../../modules/hosts/common/blocked-domains.nix), and [songbird's list](../../modules/hosts/songbird/blocked-domains.nix) holds the Datadog and Sentry domains.

## How a connection is refused

nftables matches addresses, not names, and both vendors serve some of their domains from content delivery networks that other sites share.
The `inet blocked-domains` table therefore queues the start of each connection to Suricata, which reads the server name the client sends.
Suricata marks a connection to a blocked name, and nftables answers that connection with a reset.
The name has left the machine by then, but no request has.
Every other connection leaves the queue when its handshake finishes.
The rest of it stays in the kernel.
A QUIC handshake completes only after Suricata has read an allowed name.
One it cannot read fails, and browsers then use TCP.

Suricata does not see a connection end, and it would pass a new one from the same source port unread.
It therefore forgets a connection soon after its last packet, and nftables holds back a TCP connection that reuses the port sooner.
Such a connection opens a few seconds late.
A QUIC connection fails, allowed or not, when it reuses the port of a recent one to the same address or of one that was refused.
The timeouts are in the shared module, and a refused port stays refused until the kernel forgets the connection.
Browsers then use TCP, and a program that only speaks QUIC has to try again.

The lookup that produced the address plays no part, so a program with its own encrypted DNS is covered.
Packets are read before they enter the WARP tunnel or a VPN on the host, such as Proton VPN, and the block holds with the tunnel down.
Forwarded traffic from workload networks passes the same rules.

## Add a domain

```nix
networking.blockedDomains = [
  "example.com"    # the name and its subdomains
  "*-example.com"  # every name that ends in -example.com
];
```

The build loads the generated rules in Suricata, so a rule it rejects fails the build.

## While Suricata is not running

No new public TCP or QUIC connection opens until `blocked-domains.service` is back, because the queue has no reader.
systemd restarts the service after a crash.
Private addresses, Mesh, and the WARP tunnel's own packets skip the queue, so SSH over the LAN or Mesh keeps working.

This removes the connection block until the next firewall reload, and [the DNS block](blocked-domains-dns.md#turn-it-off) has its own switch:

```bash
sudo nft delete table inet blocked-domains
```

## What passes

- A connection that uses Encrypted Client Hello with an allowed outer server name.
- A TCP connection that omits its server name, such as HTTPS to a bare IP address.
  An inspected QUIC connection without a server name cannot complete its handshake, so the client needs a working TCP fallback.
- QUIC on a port other than 443.
- QUIC of a version other than 1 and 2 that also clears the header's fixed bit, because media traffic looks the same.
  Other versions fail when they set the bit.
- A TCP connection whose handshake Suricata cannot parse.
- Traffic through a proxy such as Tor, and from the qBittorrent network namespace.
- A request for a blocked name over a connection already open to an allowed one, such as when one certificate covers both.
- Data that a site collects on its own domain and forwards to a vendor.
- DNS lookups that [the DNS block](blocked-domains-dns.md#what-skips-it) does not see, which still answer.

## See what was refused

```bash
journalctl -t blocked-domains
```

Each entry carries the matched domain, the requested name, and the source port.
The filter skips an entry when the journal is busy, so the log can miss refusals.
Its `action` reads `allowed` because nftables, not Suricata, refuses the connection.

## Test

```bash
nix build ".#checks.x86_64-linux.blocked-domains" ".#checks.x86_64-linux.blocked-domains-browsers"
```
