#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../config/lab.env
source "$LAB_ROOT/config/lab.env"

allow_owned_profile=0
running_owned_profile=0
if (($# > 0)); then
    if [[ "$#" != 1 ]] || [[ "$1" != "--owned-profile" && "$1" != "--running-owned-profile" ]] ||
        [[ ! -f "$LAB_ROOT/.atlas-lab/profile-owned" ]] ||
        [[ "$(cat "$LAB_ROOT/.atlas-lab/profile-owned")" != "$LAB_PROFILE" ]]; then
        printf "Usage: ./lab.sh preflight [--owned-profile|--running-owned-profile] (options require this lab's ownership marker)\n" >&2
        exit 2
    fi
    allow_owned_profile=1
    if [[ "$1" == "--running-owned-profile" ]]; then
        if ! command -v minikube >/dev/null 2>&1 ||
            ! minikube status --profile "$LAB_PROFILE" >/dev/null 2>&1; then
            printf 'The running-profile preflight option requires the owned Minikube profile to be running.\n' >&2
            exit 2
        fi
        running_owned_profile=1
    fi
fi

pass_count=0
warn_count=0
fail_count=0

pass() {
    printf 'PASS: %s\n' "$1"
    ((pass_count += 1))
}

warn() {
    printf 'WARN: %s\n' "$1"
    ((warn_count += 1))
}

fail() {
    printf 'FAIL: %s\n' "$1"
    ((fail_count += 1))
}

version_at_least() {
    local actual="${1#v}"
    local minimum="${2#v}"
    local oldest
    oldest="$(printf '%s\n%s\n' "$minimum" "$actual" | sort -V | head -n 1)"
    [[ "$oldest" == "$minimum" ]]
}

check_version() {
    local name="$1"
    local actual="$2"
    local minimum="$3"
    if [[ -z "$actual" ]]; then
        fail "$name version could not be determined."
    elif version_at_least "$actual" "$minimum"; then
        pass "$name $actual (minimum $minimum)."
    else
        fail "$name $actual is below the required minimum $minimum."
    fi
}

check_command() {
    local name="$1"
    if command -v "$name" >/dev/null 2>&1; then
        pass "$name is available."
        return 0
    fi
    fail "$name is not installed."
    return 1
}

printf 'Atlas lab preflight (read-only)\n'
printf 'Profile: %s\n\n' "$LAB_PROFILE"

if [[ "$(uname -s)" == "Linux" ]]; then
    pass "Linux host detected."
else
    fail "This phase supports Linux hosts only."
fi

if grep -Eq '^ID="?arch"?$' /etc/os-release 2>/dev/null; then
    pass "Arch Linux detected; package installation support is available."
else
    warn "This machine is not Arch Linux. Preflight can continue, but the installer currently supports Arch Linux only."
fi

bash_version="${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}.${BASH_VERSINFO[2]}"
check_version "Bash" "$bash_version" "$MIN_BASH_VERSION"

if check_command docker; then
    docker_server_version="$(docker version --format '{{.Server.Version}}' 2>/dev/null || true)"
    if [[ -n "$docker_server_version" ]]; then
        check_version "Docker server" "$docker_server_version" "$MIN_DOCKER_VERSION"
    else
        fail "Docker daemon is not reachable by the current user; no sudo fallback is attempted."
    fi
fi

if check_command minikube; then
    minikube_json="$(minikube version --output=json 2>/dev/null || true)"
    minikube_version="$(sed -nE 's/.*"minikubeVersion":"v?([^"]+)".*/\1/p' <<<"$minikube_json" | head -n 1)"
    check_version "Minikube" "$minikube_version" "$MIN_MINIKUBE_VERSION"
fi

if check_command kubectl; then
    kubectl_json="$(kubectl version --client -o=json 2>/dev/null || true)"
    kubectl_version="$(sed -nE 's/.*"gitVersion":[[:space:]]*"v?([^"]+)".*/\1/p' <<<"$kubectl_json" | head -n 1)"
    check_version "kubectl" "$kubectl_version" "$MIN_KUBECTL_VERSION"
fi

if check_command node; then
    node_version="$(node --version 2>/dev/null || true)"
    check_version "Node.js" "$node_version" "$MIN_NODE_VERSION"
fi

if check_command npm; then
    npm_version="$(npm --version 2>/dev/null || true)"
    check_version "npm" "$npm_version" "$MIN_NPM_VERSION"
fi

if check_command uv; then
    uv_version="$(uv --version 2>/dev/null | awk '{print $2}' || true)"
    check_version "uv" "$uv_version" "$MIN_UV_VERSION"
    if [[ -x "$LAB_ROOT/.venv/bin/ansible-playbook" ]]; then
        ansible_version="$("$LAB_ROOT/.venv/bin/ansible-playbook" --version 2>/dev/null | sed -n '1p' || true)"
    else
        ansible_version=""
    fi
    if [[ -n "$ansible_version" ]]; then
        pass "Project-local $ansible_version."
    else
        fail "Ansible Core is not available in the uv environment; run ./lab.sh install."
    fi
    if [[ -f "$LAB_ROOT/collections/ansible_collections/kubernetes/core/MANIFEST.json" ]]; then
        pass "The kubernetes.core Ansible collection is installed locally."
    else
        fail "The kubernetes.core Ansible collection is missing; run ./lab.sh install."
    fi
fi

check_command curl || true
check_command ss || true

available_memory_mib="$(awk '/^MemAvailable:/ {print int($2 / 1024)}' /proc/meminfo 2>/dev/null)"
if [[ "$available_memory_mib" =~ ^[0-9]+$ ]]; then
    if ((available_memory_mib >= MIN_AVAILABLE_MEMORY_MIB)); then
        pass "Available memory: ${available_memory_mib} MiB (minimum ${MIN_AVAILABLE_MEMORY_MIB} MiB)."
    elif ((running_owned_profile)); then
        warn "Available memory: ${available_memory_mib} MiB is below the new-profile threshold; continuing because the owned profile is already running."
    else
        fail "Available memory: ${available_memory_mib} MiB; at least ${MIN_AVAILABLE_MEMORY_MIB} MiB is required for the full profile."
    fi
else
    fail "Could not determine available memory from /proc/meminfo."
fi

free_disk_kib="$(df -Pk "$LAB_ROOT" 2>/dev/null | awk 'NR == 2 {print $4}')"
if [[ "$free_disk_kib" =~ ^[0-9]+$ ]]; then
    if ((free_disk_kib >= MIN_FREE_DISK_KIB)); then
        pass "Free disk: ${free_disk_kib} KiB (minimum ${MIN_FREE_DISK_KIB} KiB)."
    elif ((running_owned_profile)); then
        warn "Free disk: ${free_disk_kib} KiB is below the new-profile threshold; continuing because the owned profile is already running."
    else
        fail "Free disk: ${free_disk_kib} KiB; at least ${MIN_FREE_DISK_KIB} KiB is required."
    fi
else
    fail "Could not determine free disk space."
fi

if command -v getconf >/dev/null 2>&1; then
    logical_cpus="$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)"
else
    logical_cpus="$(nproc 2>/dev/null || true)"
fi
if [[ "$logical_cpus" =~ ^[0-9]+$ ]]; then
    if ((logical_cpus >= MIN_LOGICAL_CPUS)); then
        pass "Logical CPUs: $logical_cpus (minimum $MIN_LOGICAL_CPUS)."
    elif ((running_owned_profile)); then
        warn "Logical CPUs: $logical_cpus is below the new-profile threshold; continuing because the owned profile is already running."
    else
        fail "Logical CPUs: $logical_cpus; at least $MIN_LOGICAL_CPUS are required."
    fi
else
    fail "Could not determine the logical CPU count."
fi

if command -v ss >/dev/null 2>&1; then
    for port in "$LAB_DASHBOARD_PORT" "$LAB_DEMO_PORT"; do
        if [[ -z "$(ss -H -ltn "sport = :$port" 2>/dev/null)" ]]; then
            pass "Localhost port $port is available."
        else
            fail "Localhost port $port is already in use."
        fi
    done
fi

if command -v minikube >/dev/null 2>&1; then
    profiles_json="$(minikube profile list -o json 2>/dev/null || true)"
    if grep -Fq "\"$LAB_PROFILE\"" <<<"$profiles_json"; then
        if ((allow_owned_profile)); then
            pass "Existing Minikube profile $LAB_PROFILE is marked as lab-owned and eligible for recovery."
        else
            fail "Minikube profile $LAB_PROFILE already exists. It will not be reused or overwritten automatically."
        fi
    else
        pass "No existing Minikube profile named $LAB_PROFILE."
    fi
fi

if command -v curl >/dev/null 2>&1; then
    registry_status="$(curl --silent --output /dev/null --write-out '%{http_code}' --max-time 5 https://registry-1.docker.io/v2/ 2>/dev/null || true)"
    if [[ "$registry_status" =~ ^[0-9]{3}$ && "$registry_status" != "000" ]]; then
        pass "Container registry is reachable (HTTP $registry_status; no image was pulled)."
    else
        warn "Container registry could not be reached. Setup may require network access or cached images."
    fi
fi

inotify_instances="$(cat /proc/sys/fs/inotify/max_user_instances 2>/dev/null || true)"
inotify_watches="$(cat /proc/sys/fs/inotify/max_user_watches 2>/dev/null || true)"
if [[ "$inotify_instances" =~ ^[0-9]+$ && "$inotify_watches" =~ ^[0-9]+$ ]]; then
    if ((inotify_instances < 128 || inotify_watches < 8192)); then
        warn "inotify limits may be low (instances=$inotify_instances, watches=$inotify_watches). If the Vite watcher fails, consider: sudo sysctl -w fs.inotify.max_user_instances=1024 fs.inotify.max_user_watches=524288"
    else
        pass "inotify limits are sufficient for the dashboard watcher."
    fi
else
    warn "Could not read inotify limits; this is only relevant if the dashboard watcher reports an error."
fi

printf '\nSummary: %d PASS, %d WARN, %d FAIL\n' "$pass_count" "$warn_count" "$fail_count"
if ((fail_count > 0)); then
    exit 1
fi
