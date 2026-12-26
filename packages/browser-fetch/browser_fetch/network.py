# Copyright (c) 2026 Bad3r
"""Which addresses are public, for the fetches of an agent's WebFetch (--public-only)."""

from __future__ import annotations

import ipaddress
import socket

# What the IANA special-purpose registries set aside, and multicast: this
# machine, private and link-local networks, carrier-grade NAT, documentation.
LOCAL_IPV4 = (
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
LOCAL_IPV6 = (
    "::/3",
    "4000::/2",
    "8000::/1",
    "2001::/23",
    "2001:db8::/32",
    "2002::/16",
    "3fff::/20",
)
_LOCAL = tuple(ipaddress.ip_network(network) for network in (*LOCAL_IPV4, *LOCAL_IPV6))


def is_public(address: str) -> bool:
    """Whether a numeric address is a public host's."""
    parsed = ipaddress.ip_address(address)
    return not any(parsed in network for network in _LOCAL)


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
