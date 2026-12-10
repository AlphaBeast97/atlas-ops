#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

if (($# > 0)); then
    printf 'Usage: ./lab.sh up\n' >&2
    exit 2
fi

require_regular_user

if profile_is_owned && profile_exists && minikube status --profile "$LAB_PROFILE" >/dev/null 2>&1; then
    if ! "$SCRIPT_DIR/preflight.sh" --running-owned-profile; then
        printf 'Preflight failed. No deployment was attempted.\n' >&2
        exit 1
    fi

    printf 'Profile %s is already running; skipping cluster setup.\n' "$LAB_PROFILE"
else
    "$SCRIPT_DIR/setup.sh"
fi

"$SCRIPT_DIR/deploy.sh"
"$SCRIPT_DIR/status.sh"
