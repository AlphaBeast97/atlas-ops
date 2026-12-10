#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

if (($# > 0)); then
    printf 'Usage: ./lab.sh dashboard\n' >&2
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

if ! minikube --profile "$LAB_PROFILE" kubectl -- --context="$LAB_PROFILE" get \
    deployment/atlas-demo deployment/atlas-demo-b \
    --namespace=atlas-demo >/dev/null 2>&1; then
    printf 'Deploy both demo websites first with "./lab.sh deploy".\n' >&2
    exit 1
fi

if ! require_confirmation "Build and deploy the dashboard, enable metrics-server, and load local images?"; then
    exit 0
fi

docker build \
    --tag atlas-dashboard-api:local \
    --file "$LAB_ROOT/api/Dockerfile" \
    "$LAB_ROOT/api"
docker build \
    --tag atlas-dashboard-ui:local \
    --file "$LAB_ROOT/web/Dockerfile" \
    "$LAB_ROOT/web"

api_image_id="$(docker image inspect --format='{{.Id}}' atlas-dashboard-api:local)"
ui_image_id="$(docker image inspect --format='{{.Id}}' atlas-dashboard-ui:local)"
api_image="atlas-dashboard-api:${api_image_id#sha256:}"
ui_image="atlas-dashboard-ui:${ui_image_id#sha256:}"

docker image tag atlas-dashboard-api:local "$api_image"
docker image tag atlas-dashboard-ui:local "$ui_image"

minikube --profile "$LAB_PROFILE" image load --overwrite "$api_image"
minikube --profile "$LAB_PROFILE" image load --overwrite "$ui_image"

exec "$SCRIPT_DIR/uv.sh" run --no-sync ansible-playbook \
    "$LAB_ROOT/playbooks/dashboard.yml" \
    --extra-vars "dashboard_api_image=$api_image dashboard_ui_image=$ui_image"
