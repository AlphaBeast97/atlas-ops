#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

if (($# > 0)); then
    printf 'Usage: ./lab.sh down|teardown\n' >&2
    exit 2
fi

require_regular_user

if ! profile_is_owned; then
    printf 'No lab ownership marker is present. Refusing to delete any Minikube profile.\n' >&2
    exit 1
fi

if profile_exists; then
    if ! require_confirmation "Delete only the lab-owned Minikube profile $LAB_PROFILE?"; then
        exit 0
    fi
    "$SCRIPT_DIR/uv.sh" run --no-sync ansible-playbook \
        "$LAB_ROOT/playbooks/teardown.yml" \
        --extra-vars atlas_confirm_teardown=true
else
    if ! require_confirmation "Profile $LAB_PROFILE is absent; clear its stale lab ownership marker?"; then
        exit 0
    fi
fi

rm -f -- "$PROFILE_MARKER"
printf 'Lab profile ownership marker cleared. Other Minikube profiles were not touched.\n'
