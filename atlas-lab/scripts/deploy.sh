#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

if (($# > 0)); then
    printf 'Usage: ./lab.sh deploy\n' >&2
    exit 2
fi

require_regular_user

if ! profile_is_owned; then
    printf 'The lab does not own profile %s. Run "./lab.sh setup" first.\n' "$LAB_PROFILE" >&2
    exit 1
fi

if ! profile_exists || ! minikube status --profile "$LAB_PROFILE" >/dev/null 2>&1; then
    printf 'Profile %s is not running. Run "./lab.sh setup" and resolve any errors first.\n' "$LAB_PROFILE" >&2
    exit 1
fi

if ! require_confirmation "Deploy two demo websites (four replicas total) and download the nginx image if needed?"; then
    exit 0
fi

exec "$SCRIPT_DIR/uv.sh" run --no-sync ansible-playbook "$LAB_ROOT/playbooks/demo.yml"
