# Copyright (c) 2026 Bad3r

"""Nix package updater library.

This library provides utilities for updating Nix packages in flakes,
including version fetching, hash calculation, and file modification.
"""

# Dependency hash calculation
from .deps import calculate_dependency_hash

# Hash utilities
from .hash import calculate_url_hash

# Hashes file I/O
from .hashes_file import load_hashes, package_lock, replace_text, restored_on_error, save_hashes

# HTTP utilities
from .http import JsonArray, JsonObject, JsonValue, fetch_json, fetch_text

# Nix commands
from .nix import (
    NixCommandError,
    nix_build,
    nix_hash_file,
)

# Platform utilities
from .platforms import calculate_platform_hashes

# Version fetching
from .version import (
    fetch_github_latest_release,
    fetch_github_latest_tag,
    fetch_github_latest_tag_version,
    fetch_version_from_text,
)

__all__ = [
    "JsonArray",
    "JsonObject",
    "JsonValue",
    "NixCommandError",
    "calculate_dependency_hash",
    "calculate_platform_hashes",
    "calculate_url_hash",
    "fetch_github_latest_release",
    "fetch_github_latest_tag",
    "fetch_github_latest_tag_version",
    "fetch_json",
    "fetch_text",
    "fetch_version_from_text",
    "load_hashes",
    "nix_build",
    "nix_hash_file",
    "package_lock",
    "replace_text",
    "restored_on_error",
    "save_hashes",
]
