#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "${script_dir}/test_backup_guard.py" "${1:-${script_dir}/../../modules/agents/hooks/backup-guard.py}"
