#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

# Isolate fixture commits from the operator's git configuration.
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "${script_dir}/test_scope.py" "${1:-${script_dir}/../..}"
