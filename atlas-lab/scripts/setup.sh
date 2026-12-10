#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

if (($# > 0)); then
    printf 'Usage: ./lab.sh setup\n' >&2
    exit 2
fi

require_regular_user

resume_owned_profile=false
if profile_is_owned; then
    resume_owned_profile=true
elif profile_exists; then
    printf 'Profile %s already exists but is not marked as lab-owned. It will not be reused or changed.\n' "$LAB_PROFILE" >&2
    exit 1
fi

if [[ "$resume_owned_profile" == true ]]; then
    if profile_exists && minikube status --profile "$LAB_PROFILE" >/dev/null 2>&1; then
        preflight_args=(--running-owned-profile)
    else
        preflight_args=(--owned-profile)
    fi
else
    preflight_args=()
fi

if ! "$SCRIPT_DIR/preflight.sh" "${preflight_args[@]}"; then
    printf 'Preflight failed. Cluster creation was not attempted.\n' >&2
    exit 1
fi

if [[ "$resume_owned_profile" == true ]]; then
    confirmation="Recover or converge the lab-owned profile $LAB_PROFILE, download required images, and allocate up to 5.5 GiB?"
else
    confirmation="Create Minikube profile $LAB_PROFILE, download required images, and allocate up to 5.5 GiB?"
fi

if ! require_confirmation "$confirmation"; then
    exit 0
fi

if profile_exists && ! profile_is_owned; then
    printf 'Profile %s appeared during setup checks. Refusing to start or change it.\n' "$LAB_PROFILE" >&2
    exit 1
fi

mkdir -p "$STATE_DIR"
printf '%s\n' "$LAB_PROFILE" >"$PROFILE_MARKER"

if ! "$SCRIPT_DIR/uv.sh" run --no-sync ansible-playbook "$LAB_ROOT/playbooks/cluster.yml"; then
    printf 'Ansible did not finish cluster setup. Ownership was retained so a confirmed retry can recover only this profile.\n' >&2
    exit 1
fi
