# Copyright (c) 2026 Bad3r
"""Check that _vm-sleep.py ignores vanished sessions when finding graphical users."""

import importlib.util
import io
import os
import stat
import sys
import tempfile
import types
from contextlib import redirect_stdout
from pathlib import Path

sys.modules["libvirt"] = types.SimpleNamespace(
    libvirtError=Exception,
    virConnect=object,
    virDomain=object,
)
spec = importlib.util.spec_from_file_location("vm_sleep", sys.argv[1])
if spec is None or spec.loader is None:
    msg = f"cannot load {sys.argv[1]}"
    raise SystemExit(msg)
vm_sleep = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vm_sleep)


def expect(condition: object, what: str, /) -> None:
    """Fail the check with a message; assert statements vanish under -O."""
    if not condition:
        raise AssertionError(what)


def main() -> None:
    """Exercise graphical_users with a stub loginctl."""
    with tempfile.TemporaryDirectory() as tmp:
        bindir = Path(tmp)
        stub = bindir / "loginctl"
        stub.write_text(
            "#!/bin/sh\n"
            'if [ "$1" = list-sessions ]; then\n'
            "  printf 'c1 1000 vx seat0 tty1\\n'\n"
            "  printf '\\n'\n"
            "  printf 'c2 1000 vx seat0 tty2\\n'\n"
            "  printf 'c3 1001 other seat0 tty3\\n'\n"
            "  printf 'c4 1002 idle seat0 tty4\\n'\n"
            "  printf 'c5 1003 cli - pts/0\\n'\n"
            "  echo c6\n"
            "  echo c7\n"
            "  exit 0\n"
            "fi\n"
            'case "$2" in\n'
            "  c1) echo \"No session 'c1' known\" >&2; exit 1 ;;\n"
            "  c2) printf 'Type=x11\\nActive=yes\\nUser=1000\\n' ;;\n"
            "  c3) printf 'Type=wayland\\nActive=yes\\nUser=1001\\n' ;;\n"
            "  c4) printf 'Type=x11\\nActive=no\\nUser=1002\\n' ;;\n"
            "  c5) printf 'Type=tty\\nActive=yes\\nUser=1003\\n' ;;\n"
            "  c6) printf 'Type=x11\\nActive=yes\\nUser=bad\\n' ;;\n"
            "  c7) printf 'Type=x11\\nActive=yes\\n' ;;\n"
            "  *) exit 2 ;;\n"
            "esac\n"
        )
        stub.chmod(stub.stat().st_mode | stat.S_IXUSR)
        old_path = os.environ.get("PATH", "")
        os.environ["PATH"] = f"{bindir}:{old_path}"
        try:
            output = io.StringIO()
            with redirect_stdout(output):
                uids = vm_sleep.graphical_users()
        finally:
            os.environ["PATH"] = old_path
        expect("No session 'c1' known" in output.getvalue(), "missing loginctl diagnostic")
        for session in ("c6", "c7"):
            expect(
                f"skipping session {session}" in output.getvalue(), f"silent invalid UID: {session}"
            )
        expect(uids == {1000, 1001}, f"unexpected graphical users: {uids!r}")


if __name__ == "__main__":
    main()
