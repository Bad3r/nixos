import base64
import hashlib
import os
import secrets
import sys

password = secrets.token_hex(32)
if "CREDENTIALS_DIRECTORY" in os.environ:
    with open(os.environ["CREDENTIALS_DIRECTORY"] + "/webui-password") as f:
        password = f.read().rstrip("\n")
    if not password:
        sys.exit("the Web UI password is empty")
# The format of Utils::Password::PBKDF2 in qBittorrent.
salt = secrets.token_bytes(16)
key = hashlib.pbkdf2_hmac("sha512", password.encode(), salt, 100000)
value = ":".join(base64.b64encode(part).decode() for part in (salt, key))
with open(sys.argv[1], "r+") as f:
    before, header, after = f.read().partition("[Preferences]\n")
    if not header:
        sys.exit("qBittorrent.conf has no [Preferences] section")
    f.seek(0)
    f.write(f'{before}{header}WebUI\\Password_PBKDF2="@ByteArray({value})"\n{after}')
