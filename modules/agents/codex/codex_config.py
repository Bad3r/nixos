# Copyright (c) 2026 Bad3r
"""Build config.toml for _wrapper.sh.

``BASE --save-trust`` moves the trust Codex saved into the user's projects, and
``BASE HASH`` prints the merged configuration for the inputs with that hash.
"""

import sys
from pathlib import Path

import tomlkit
from codex_merge import merged_config
from codex_saved import keep_saved
from codex_trust import record, save_trust


def main() -> None:
    """Run the step that the launcher asks for."""
    base = Path(sys.argv[1])
    merged = merged_config(base, base.parent)
    if sys.argv[2:] == ["--save-trust"]:
        save_trust(base.parent, merged)
    else:
        comments = record(sys.argv[2], merged) + keep_saved(base.parent, merged)
        sys.stdout.write(tomlkit.dumps(merged) + comments)


if __name__ == "__main__":
    main()
