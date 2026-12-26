#!/usr/bin/env bash
# shellcheck shell=bash
# Runs the packaged cp-progress in a pseudo-terminal, next to the real cp.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "${script_dir}/test_cp_progress.py"
