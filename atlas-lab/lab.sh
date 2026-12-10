#!/usr/bin/env bash
set -Eeuo pipefail

LAB_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
command_name="${1:-help}"

if (($# > 0)); then
    shift
fi

case "$command_name" in
    install)
        exec "$LAB_ROOT/scripts/install.sh" "$@"
        ;;
    preflight)
        exec "$LAB_ROOT/scripts/preflight.sh" "$@"
        ;;
    setup)
        exec "$LAB_ROOT/scripts/setup.sh" "$@"
        ;;
    deploy)
        exec "$LAB_ROOT/scripts/deploy.sh" "$@"
        ;;
    dashboard)
        exec "$LAB_ROOT/scripts/dashboard.sh" "$@"
        ;;
    up)
        exec "$LAB_ROOT/scripts/up.sh" "$@"
        ;;
    status)
        exec "$LAB_ROOT/scripts/status.sh" "$@"
        ;;
    test)
        exec "$LAB_ROOT/scripts/test.sh" "$@"
        ;;
    down|teardown)
        exec "$LAB_ROOT/scripts/teardown.sh" "$@"
        ;;
    uninstall)
        exec "$LAB_ROOT/scripts/uninstall.sh" "$@"
        ;;
    python)
        exec "$LAB_ROOT/scripts/uv.sh" "$@"
        ;;
    help|-h|--help)
        cat <<'EOF'
Usage: ./lab.sh <command>

Available commands:
  install     Check for missing host prerequisites and ask before installing
  preflight   Run read-only system and resource checks
  setup       Create the dedicated three-node Minikube profile
  deploy      Deploy two demo websites with four replicas total
  dashboard   Build and deploy the read-only infrastructure dashboard
  up          Preflight, set up if needed, deploy, and show status
  down        Remove the entire lab-owned cluster and deployed resources
  status      Show the lab-owned profile and its nodes/pods
  test        Run bounded load, pod-loss, Site A outage, or all scenarios
  teardown    Alias for down; delete only the lab-owned profile after confirmation
  uninstall   Remove only host packages recorded as installed by this lab
  python      Run uv with the Python environment and cache kept in this project
  help        Show this help

Backup and restore commands will be added in later phases.
EOF
        ;;
    backup|restore)
        printf 'Command "%s" is planned but not implemented yet.\n' "$command_name" >&2
        exit 2
        ;;
    *)
        printf 'Unknown command: %s\n' "$command_name" >&2
        printf 'Run "./lab.sh help" for available commands.\n' >&2
        exit 2
        ;;
esac
