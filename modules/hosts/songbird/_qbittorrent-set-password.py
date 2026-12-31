# Copyright (c) 2026 Bad3r
"""Put the hash of the Web UI password into qBittorrent.conf in the current folder.

The password comes from standard input. With --random, nobody knows it.
"""

import base64
import hashlib
import secrets
import sys
from pathlib import Path

if sys.argv[1:] == ["--random"]:
    password = secrets.token_hex(32)
else:
    password = sys.stdin.read().rstrip("\n")
    if not password:
        sys.exit("the Web UI password is empty")
# The format of Utils::Password::PBKDF2 in qBittorrent.
salt = secrets.token_bytes(16)
key = hashlib.pbkdf2_hmac("sha512", password.encode(), salt, 100000)
value = ":".join(base64.b64encode(part).decode() for part in (salt, key))
with Path("qBittorrent.conf").open("r+") as f:
    before, header, after = f.read().partition("[Preferences]\n")
    if not header:
        sys.exit("qBittorrent.conf has no [Preferences] section")
    f.seek(0)
    f.write(f'{before}{header}WebUI\\Password_PBKDF2="@ByteArray({value})"\n{after}')
