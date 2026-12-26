#!/usr/bin/env bash
set -euo pipefail
dir="$(dirname -- "$0")"
python3 "$dir/test_update.py"
python3 "$dir/test_staging.py"
