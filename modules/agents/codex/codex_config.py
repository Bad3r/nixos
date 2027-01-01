# Copyright (c) 2026 Bad3r
"""Build config.toml for _wrapper.sh from the base config and the files beside it."""

import sys
from typing import TYPE_CHECKING

import tomlkit
from codex_merge import merged_config
from codex_saved import keep_saved
from codex_trust import record, save_trust

if TYPE_CHECKING:
    from pathlib import Path


def main(base: Path, step: str) -> None:
    """Save trust for the step ``--save-trust``; otherwise print the config for that input hash."""
    merged = merged_config(base, base.parent)
    if step == "--save-trust":
        save_trust(base.parent, merged)
    else:
        comments = record(step, merged) + keep_saved(base.parent, merged)
        sys.stdout.write(tomlkit.dumps(merged) + comments)
