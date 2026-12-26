# Copyright (c) 2026 Bad3r
"""Which addresses are public, for the fetches of an agent's WebFetch (--public-only)."""

from __future__ import annotations

import ipaddress
import json
import socket
import subprocess
from typing import TYPE_CHECKING

from browser_fetch import tools

if TYPE_CHECKING:
    from collections.abc import Iterable

type Network = ipaddress.IPv4Network | ipaddress.IPv6Network

# What the IANA special-purpose registries set aside, and multicast: this
# machine, private and link-local networks, carrier-grade NAT, documentation.
_IPV4 = (
    "0.0.0.0/8",
    "10.0.0.0/8",
    "100.64.0.0/10",
    "127.0.0.0/8",
    "169.254.0.0/16",
    "172.16.0.0/12",
    "192.0.0.0/24",
    "192.0.2.0/24",
    "192.168.0.0/16",
    "198.18.0.0/15",
    "198.51.100.0/24",
    "203.0.113.0/24",
    "224.0.0.0/3",
)
# All but the global unicast 2000::/3, which leaves out ::1, unique local and
# link-local addresses, and IPv4 ones written as IPv6; then the parts of
# 2000::/3 that are tunnels, which embed an IPv4 address, or documentation.
_IPV6 = (
    "::/3",
    "4000::/2",
    "8000::/1",
    "2001::/23",
    "2001:db8::/32",
    "2002::/16",
    "3fff::/20",
)
_RESERVED: tuple[Network, ...] = tuple(ipaddress.ip_network(n) for n in (*_IPV4, *_IPV6))


def _interfaces() -> list[Network]:
    """The networks of this machine's addresses, which may be global ones."""
    ran = subprocess.run(
        [tools.IP, "-json", "address", "show"], capture_output=True, timeout=10, check=True
    )
    # A point-to-point link's "address" is its peer, whose network prefixlen describes.
    return [
        ipaddress.ip_network(f"{info[end]}/{info['prefixlen']}", strict=False)
        for link in json.loads(ran.stdout)
        for info in link.get("addr_info", [])
        for end in ("local", "address")
        if end in info
    ]


def local() -> list[Network]:
    """Every network that is not public, as this machine sees it now."""
    return [*_RESERVED, *_interfaces()]


def is_local(address: str, networks: Iterable[Network]) -> bool:
    """Whether a numeric address is in one of the networks."""
    parsed = ipaddress.ip_address(address)
    return any(parsed in network for network in networks)


def local_ipv4(allowed: Iterable[str]) -> list[ipaddress.IPv4Network]:
    """The local IPv4 networks, with the allowed addresses cut out of them."""
    networks = [n for n in local() if isinstance(n, ipaddress.IPv4Network)]
    for address in map(ipaddress.ip_address, allowed):
        if isinstance(address, ipaddress.IPv4Address):
            one = ipaddress.IPv4Network(address)
            networks = [
                part
                for network in networks
                for part in (network.address_exclude(one) if address in network else [network])
            ]
    return networks


def addresses(host: str, port: int) -> list[str]:
    """Every address the host name or numeric host stands for; OSError when it has none."""
    try:
        # As bytes: a str goes through Python's own IDNA encoding.
        found = socket.getaddrinfo(host.encode("ascii"), port, type=socket.SOCK_STREAM)
    except UnicodeError as error:
        raise OSError(str(error)) from None
    # A link-local answer carries its interface after a "%".
    numeric = (str(entry[4][0]).partition("%")[0] for entry in found)
    return list(dict.fromkeys(str(ipaddress.ip_address(address)) for address in numeric))
