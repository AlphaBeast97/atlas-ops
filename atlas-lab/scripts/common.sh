#!/usr/bin/env bash

LAB_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../config/lab.env
source "$LAB_ROOT/config/lab.env"
STATE_DIR="$LAB_ROOT/.atlas-lab"
PROFILE_MARKER="$STATE_DIR/profile-owned"

profile_exists() {
    local profiles_json
    profiles_json="$(minikube profile list -o json 2>/dev/null || true)"
    grep -Eq "\"Name\"[[:space:]]*:[[:space:]]*\"${LAB_PROFILE}\"" <<<"$profiles_json"
}

profile_is_owned() {
    [[ -f "$PROFILE_MARKER" ]] && [[ "$(cat "$PROFILE_MARKER")" == "$LAB_PROFILE" ]]
}

require_confirmation() {
    local prompt="$1"
    local answer=""

    if [[ ! -r /dev/tty ]]; then
        printf 'Interactive confirmation is required. No changes were made.\n' >&2
        return 1
    fi

    printf '%s [y/N] ' "$prompt"
    if ! IFS= read -r answer 2>/dev/null </dev/tty; then
        printf 'Could not read interactive confirmation. No changes made.\n' >&2
        return 1
    fi
    case "$answer" in
        y|Y|yes|YES) return 0 ;;
        *) printf 'Cancelled. No changes made.\n'; return 1 ;;
    esac
}

require_regular_user() {
    if ((EUID == 0)); then
        printf 'Run this command as your normal user, not as root.\n' >&2
        return 1
    fi
}
