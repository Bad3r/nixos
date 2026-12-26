# Copyright (c) 2026 Bad3r
"""Send one crafted DHCPREQUEST for the workloads-lease-limit test.

usage: dhcp-request.py '<json>'

The JSON object names `iface`, `source` (the IPv4 source), `chaddr`, `address`
(the one asked for) and `server`; `htype`, `hlen`, `client_id` (hex) and
`fragment` (the size of the first IP fragment's payload) are optional. With
`wait`, the script exits non-zero unless the server acknowledges the request.
"""

import ipaddress
import json
import os
import socket
import struct
import sys
import time
from pathlib import Path
from typing import Any

COOKIE = b"\x63\x82\x53\x63"
REQUEST, ACK = 3, 5
MORE_FRAGMENTS = 0x2000


def checksum(data: bytes) -> int:
    """Return the IPv4 header checksum."""
    total = sum(struct.unpack(f"!{len(data) // 2}H", data))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


def option(code: int, value: bytes) -> bytes:
    """Return one DHCP option."""
    return bytes([code, len(value)]) + value


def packed(address: str) -> bytes:
    """Return an IPv4 address as bytes."""
    return ipaddress.IPv4Address(address).packed


def datagram(spec: dict[str, Any], xid: bytes) -> bytes:
    """Return the UDP datagram that carries the request."""
    options = option(53, bytes([REQUEST])) + option(54, packed(spec["server"]))
    options += option(50, packed(spec["address"]))
    if "client_id" in spec:
        options += option(61, bytes.fromhex(spec["client_id"]))
    chaddr = bytes.fromhex(spec["chaddr"].replace(":", "")).ljust(16, b"\0")
    header = struct.pack("!BBBB", 1, spec.get("htype", 1), spec.get("hlen", 6), 0)
    # The broadcast flag, so the answer needs no ARP entry.
    header += xid + struct.pack("!HH", 0, 0x8000) + bytes(16) + chaddr + bytes(192)
    message = (header + COOKIE + options + b"\xff").ljust(300, b"\0")
    return struct.pack("!HHHH", 68, 67, 8 + len(message), 0) + message


def packets(source: str, payload: bytes, fragment: int | None) -> list[bytes]:
    """Return the IPv4 packets for one datagram, cut in two after `fragment` bytes."""
    pieces = [(0, payload)]
    if fragment is not None:
        pieces = [(MORE_FRAGMENTS, payload[:fragment]), (fragment // 8, payload[fragment:])]
    result: list[bytes] = []
    identity = int.from_bytes(os.urandom(2))
    for offset, piece in pieces:
        fields = (0x45, 0, 20 + len(piece), identity, offset, 64, socket.IPPROTO_UDP)
        ends = packed(source) + packed("255.255.255.255")
        header = struct.pack("!BBHHHBBH", *fields, 0) + ends
        header = struct.pack("!BBHHHBBH", *fields, checksum(header)) + ends
        result.append(header + piece)
    return result


def acknowledged(replies: socket.socket, xid: bytes) -> bool:
    """Return whether the server acknowledges the request within its deadline."""
    deadline = time.monotonic() + 30
    while (left := deadline - time.monotonic()) > 0:
        replies.settimeout(left)
        try:
            frame = replies.recv(2048)
        except TimeoutError:
            break
        dhcp = frame[14 + (frame[14] & 0xF) * 4 + 8 :]
        if frame[23] == socket.IPPROTO_UDP and dhcp[:1] == b"\x02" and dhcp[4:8] == xid:
            # dnsmasq always puts the message type first.
            return dhcp[240:243] == option(53, bytes([ACK]))
    return False


def main() -> None:
    """Send the request the command line describes."""
    spec: dict[str, Any] = json.loads(sys.argv[1])
    xid = os.urandom(4)
    own = bytes.fromhex(
        Path(f"/sys/class/net/{spec['iface']}/address").read_text().strip().replace(":", "")
    )
    with socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(0x0800)) as link:
        link.bind((spec["iface"], 0x0800))
        for packet in packets(spec["source"], datagram(spec, xid), spec.get("fragment")):
            link.send(b"\xff" * 6 + own + b"\x08\x00" + packet)
        if spec.get("wait") and not acknowledged(link, xid):
            sys.exit(f"no DHCPACK for {spec}")


if __name__ == "__main__":
    main()
