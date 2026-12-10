#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
STATE_DIR="$LAB_ROOT/.atlas-lab"
INSTALLED_PACKAGES_FILE="$STATE_DIR/installed-packages.txt"

local_paths=("$LAB_ROOT/.venv" "$LAB_ROOT/.uv" "$LAB_ROOT/collections")
existing_local_paths=()
for path in "${local_paths[@]}"; do
    if [[ -e "$path" ]]; then
        existing_local_paths+=("$path")
    fi
done

if [[ ! -f "$INSTALLED_PACKAGES_FILE" ]] && ((${#existing_local_paths[@]} == 0)); then
    printf 'No project-local Python environment or host packages are recorded. Nothing to remove.\n'
    exit 0
fi

if ((EUID == 0)); then
    printf 'Run this command as your normal user; it requests privilege only for the package operation.\n' >&2
    exit 1
fi

if [[ -f "$INSTALLED_PACKAGES_FILE" ]] && ! command -v pacman >/dev/null 2>&1; then
    printf 'The recorded Arch packages cannot be checked because pacman is unavailable. No changes were made.\n' >&2
    exit 1
fi

recorded_packages=()
if [[ -f "$INSTALLED_PACKAGES_FILE" ]]; then
    mapfile -t recorded_packages < <(grep -E '^[[:alnum:]@._+-]+$' "$INSTALLED_PACKAGES_FILE" | sort -u)
fi
installed_packages=()
for package_name in "${recorded_packages[@]}"; do
    if pacman -Qq "$package_name" >/dev/null 2>&1; then
        installed_packages+=("$package_name")
    fi
done

if [[ ! -r /dev/tty ]]; then
    printf 'Interactive approval is required for project-local cleanup and package removal. No changes were made.\n' >&2
    exit 1
fi

if ((${#existing_local_paths[@]} > 0)); then
    printf 'Project-local environments/caches to remove:\n'
    printf '  %s\n' "${existing_local_paths[@]}"
fi
if ((${#installed_packages[@]} > 0)); then
    printf 'Host packages recorded as installed by this lab:\n'
    printf '  %s\n' "${installed_packages[@]}"
    printf 'Pacman will refuse removal if another installed package depends on them. No autoremove will run.\n'
fi
printf 'Approve removal? [y/N] '
IFS= read -r answer </dev/tty
case "$answer" in
    y|Y|yes|YES)
        ;;
    *)
        printf 'Cancelled. No changes made.\n'
        exit 0
        ;;
esac

if ((${#installed_packages[@]} > 0)); then
    if ! command -v sudo >/dev/null 2>&1; then
        printf 'sudo is required for the approved package operation, but is unavailable. Local environments were not removed.\n' >&2
        exit 1
    fi
    sudo -A pacman -R "${installed_packages[@]}"
fi

rm -f "$INSTALLED_PACKAGES_FILE"

for path in "${existing_local_paths[@]}"; do
    rm -rf -- "$path"
done

printf 'Removed the confirmed project-local environments and eligible recorded packages. Shared dependencies and pre-existing tools were left untouched.\n'
