#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

export UV_PROJECT_ENVIRONMENT="$LAB_ROOT/.venv"
export UV_CACHE_DIR="$LAB_ROOT/.uv/cache"
export UV_PYTHON_INSTALL_DIR="$LAB_ROOT/.uv/python"
export ANSIBLE_CONFIG="$LAB_ROOT/ansible.cfg"

exec uv --project "$LAB_ROOT" "$@"
