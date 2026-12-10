#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

if (($# > 0)); then
    printf 'Usage: ./lab.sh status\n' >&2
    exit 2
fi

if ! profile_exists; then
    printf 'Minikube profile %s is not present.\n' "$LAB_PROFILE" >&2
    if profile_is_owned; then
        printf 'A stale ownership marker exists; run "./lab.sh teardown" to clear it safely.\n' >&2
    fi
    exit 1
fi

if ! profile_is_owned; then
    printf 'Profile %s exists but is not marked as lab-owned. Refusing to inspect or alter it through this project.\n' "$LAB_PROFILE" >&2
    exit 1
fi

"$SCRIPT_DIR/uv.sh" run --no-sync ansible-playbook "$LAB_ROOT/playbooks/status.yml"
