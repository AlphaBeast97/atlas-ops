#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
STATE_DIR="$LAB_ROOT/.atlas-lab"
INSTALLED_PACKAGES_FILE="$STATE_DIR/installed-packages.txt"

sync_python_environment() {
    export UV_PROJECT_ENVIRONMENT="$LAB_ROOT/.venv"
    export UV_CACHE_DIR="$LAB_ROOT/.uv/cache"
    export UV_PYTHON_INSTALL_DIR="$LAB_ROOT/.uv/python"
    uv python install "$(cat "$LAB_ROOT/.python-version")"
    uv sync --project "$LAB_ROOT" --locked
    "$SCRIPT_DIR/uv.sh" run --no-sync ansible-galaxy collection install \
        --requirements-file "$LAB_ROOT/requirements.yml" \
        --collections-path "$LAB_ROOT/collections"
}

if ((EUID == 0)); then
    printf 'Run this command as your normal user; it requests privilege only for the package operation.\n' >&2
    exit 1
fi

if [[ "$(uname -s)" != "Linux" ]] || ! grep -Eq '^ID="?arch"?$' /etc/os-release 2>/dev/null; then
    printf 'Automatic host-package installation currently supports Arch Linux only. No changes were made.\n' >&2
    exit 1
fi

if ! command -v pacman >/dev/null 2>&1; then
    printf 'pacman is unavailable. No changes were made.\n' >&2
    exit 1
fi

declare -A required_packages=(
    [docker]=docker
    [minikube]=minikube
    [kubectl]=kubectl
    [node]=nodejs
    [npm]=npm
    [uv]=uv
    [curl]=curl
    [ss]=iproute2
    [git]=git
)
missing_packages=()

for command_name in "${!required_packages[@]}"; do
    package_name="${required_packages[$command_name]}"
    if command -v "$command_name" >/dev/null 2>&1; then
        continue
    fi
    if pacman -Qq "$package_name" >/dev/null 2>&1; then
        printf 'Package %s is installed but command %s is missing from PATH. Fix PATH before retrying.\n' "$package_name" "$command_name" >&2
        exit 1
    fi
    missing_packages+=("$package_name")
done

if ((${#missing_packages[@]} == 0)); then
    printf 'All required host tools are already installed. No host package changes made.\n'
    sync_python_environment
    exit 0
fi

if [[ ! -r /dev/tty ]]; then
    printf 'Interactive approval is required to install: %s\nRun this command from a terminal. No changes were made.\n' "${missing_packages[*]}" >&2
    exit 1
fi

printf 'The following Arch packages are missing and would be installed:\n'
printf '  %s\n' "${missing_packages[@]}"
printf 'This does not upgrade the whole system or start/enable services.\n'
printf 'Approve this package installation? [y/N] '
IFS= read -r answer </dev/tty
case "$answer" in
    y|Y|yes|YES)
        ;;
    *)
        printf 'Cancelled. No changes made.\n'
        exit 0
        ;;
esac

if ! command -v sudo >/dev/null 2>&1; then
    printf 'sudo is required for the approved package operation, but is unavailable. No changes made.\n' >&2
    exit 1
fi

sudo -A pacman -S --needed "${missing_packages[@]}"

installed_now=()
for package_name in "${missing_packages[@]}"; do
    if pacman -Qq "$package_name" >/dev/null 2>&1; then
        installed_now+=("$package_name")
    fi
done

if ((${#installed_now[@]} > 0)); then
    mkdir -p "$STATE_DIR"
    touch "$INSTALLED_PACKAGES_FILE"
    for package_name in "${installed_now[@]}"; do
        if ! grep -Fxq "$package_name" "$INSTALLED_PACKAGES_FILE"; then
            printf '%s\n' "$package_name" >>"$INSTALLED_PACKAGES_FILE"
        fi
    done
    printf 'Recorded project-installed packages in %s.\n' "$INSTALLED_PACKAGES_FILE"
fi

printf 'Installation step finished. Run "./lab.sh preflight" to verify the tools and Docker daemon.\n'
sync_python_environment
