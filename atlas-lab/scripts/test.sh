#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

NAMESPACE="atlas-demo"
HEARTHSIDE_DEPLOYMENT="atlas-demo"
RIDGELINE_DEPLOYMENT="atlas-demo-b"
HEARTHSIDE_SELECTOR="atlas-demo"
RIDGELINE_SELECTOR="atlas-demo-b"
SITE_LABEL="lab.atlas/site"
REQUESTS_PER_SECOND=50
MAX_REQUESTS_PER_SECOND=100
HEARTHSIDE_URL=""
RIDGELINE_URL=""
SITE_A_NODE=""
SITE_B_NODE=""
EVENT_FILE=""
STOP_FILE=""
LOAD_PID=""
NODE_STOPPED=0
LOAD_COMMAND=()

usage() {
    cat <<'EOF'
Usage: ./lab.sh test <scenario>

Scenarios:
  load          Stress both websites for 60s (default 50 requests/second per site)
  pod-loss      Delete one Site A Hearthside replica under sustained load
  site-outage   Stop and restore only the verified Site A worker under load
  all           Run baseline, pod-loss, and Site A outage tests in sequence

Options:
  --rate N      Set the per-site request rate (1-100 requests/second)
EOF
}

fail() {
    printf 'ERROR: %s\n' "$1" >&2
    exit 1
}

if (($# == 0)) || [[ "$1" == "help" || "$1" == "-h" || "$1" == "--help" ]]; then
    usage
    exit 0
fi

scenario="$1"
shift
APPROVED_BY_COMBINED_RUN="${ATLAS_LAB_TEST_APPROVED:-0}"
while (($# > 0)); do
    case "$1" in
        --rate)
            (($# >= 2)) || fail "--rate requires an integer from 1 to $MAX_REQUESTS_PER_SECOND."
            [[ "$2" =~ ^[0-9]+$ && ${#2} -le 3 ]] \
                || fail "--rate requires an integer from 1 to $MAX_REQUESTS_PER_SECOND."
            REQUESTS_PER_SECOND=$((10#$2))
            ((REQUESTS_PER_SECOND >= 1 && REQUESTS_PER_SECOND <= MAX_REQUESTS_PER_SECOND)) \
                || fail "--rate must be between 1 and $MAX_REQUESTS_PER_SECOND."
            shift 2
            ;;
        *)
            printf 'Unexpected argument: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

case "$scenario" in
    load|pod-loss|site-outage|all) ;;
    *)
        printf 'Unknown test scenario: %s\n' "$scenario" >&2
        usage >&2
        exit 2
        ;;
esac

kubectl_lab() {
    minikube --profile "$LAB_PROFILE" kubectl -- "$@"
}

cleanup() {
    local status=$?
    trap - EXIT INT TERM
    trap '' INT TERM

    if [[ -n "$LOAD_PID" ]]; then
        if kill -0 "$LOAD_PID" 2>/dev/null; then
            kill "$LOAD_PID" 2>/dev/null || status=1
        fi
        if wait "$LOAD_PID"; then
            :
        else
            local load_status=$?
            if ((status == 0)); then
                status=$load_status
            fi
        fi
    fi

    if ((NODE_STOPPED == 1)); then
        printf 'Safety recovery: ensuring Site A worker %s is running...\n' "$SITE_A_NODE" >&2
        if minikube --profile "$LAB_PROFILE" node start "$SITE_A_NODE"; then
            if kubectl_lab wait --for=condition=Ready "node/$SITE_A_NODE" --timeout=180s; then
                NODE_STOPPED=0
            else
                printf 'ERROR: Site A worker did not become Ready during safety recovery.\n' >&2
                status=1
            fi
        elif [[ "$(docker inspect --format '{{.State.Running}}' "$SITE_A_NODE" 2>/dev/null || true)" == "true" ]] \
            && kubectl_lab wait --for=condition=Ready "node/$SITE_A_NODE" --timeout=180s; then
            printf 'Minikube reported the worker already started; Docker and Kubernetes confirm it is healthy.\n' >&2
            NODE_STOPPED=0
        else
            printf 'ERROR: Could not start Site A worker %s during safety recovery.\n' "$SITE_A_NODE" >&2
            status=1
        fi
    fi

    if [[ -n "$EVENT_FILE" ]]; then
        rm -f -- "$EVENT_FILE" "${EVENT_FILE}.tmp"
    fi
    if [[ -n "$STOP_FILE" ]]; then
        rm -f -- "$STOP_FILE"
    fi
    exit "$status"
}

on_interrupt() {
    exit 130
}

require_regular_user
command -v curl >/dev/null || fail "curl is required for host-Service route verification."
command -v minikube >/dev/null || fail "minikube is required."
command -v uv >/dev/null || fail "uv is required for the project-local Python runner."

if ! profile_is_owned; then
    fail "The lab does not own profile $LAB_PROFILE. Run ./lab.sh setup first."
fi
if ! profile_exists || ! minikube status --profile "$LAB_PROFILE" >/dev/null 2>&1; then
    fail "Profile $LAB_PROFILE is not running. Run ./lab.sh setup and resolve any errors first."
fi

kubectl_lab wait --for=condition=Ready nodes --all --timeout=15s >/dev/null

namespace_owner="$(kubectl_lab get namespace "$NAMESPACE" -o 'jsonpath={.metadata.labels.app\.kubernetes\.io/managed-by}')"
[[ "$namespace_owner" == "atlas-lab" ]] \
    || fail "Namespace $NAMESPACE is not marked as managed by atlas-lab."

for deployment in "$HEARTHSIDE_DEPLOYMENT" "$RIDGELINE_DEPLOYMENT"; do
    owner="$(kubectl_lab get deployment "$deployment" -n "$NAMESPACE" \
        -o 'jsonpath={.metadata.labels.app\.kubernetes\.io/managed-by}')"
    [[ "$owner" == "atlas-lab" ]] \
        || fail "Deployment $deployment is not marked as managed by atlas-lab."
    replicas="$(kubectl_lab get deployment "$deployment" -n "$NAMESPACE" \
        -o 'jsonpath={.spec.replicas}/{.status.readyReplicas}')"
    [[ "$replicas" == "2/2" ]] \
        || fail "Deployment $deployment must have 2/2 Ready replicas before testing (found ${replicas:-unknown})."
done

for service in "$HEARTHSIDE_DEPLOYMENT" "$RIDGELINE_DEPLOYMENT"; do
    owner="$(kubectl_lab get service "$service" -n "$NAMESPACE" \
        -o 'jsonpath={.metadata.labels.app\.kubernetes\.io/managed-by}')"
    [[ "$owner" == "atlas-lab" ]] \
        || fail "Service $service is not marked as managed by atlas-lab."
done

mapfile -t all_nodes < <(kubectl_lab get nodes -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}')
mapfile -t site_a_nodes < <(kubectl_lab get nodes -l "$SITE_LABEL=site-a" \
    -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}')
mapfile -t site_b_nodes < <(kubectl_lab get nodes -l "$SITE_LABEL=site-b" \
    -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}')
mapfile -t control_plane_nodes < <(kubectl_lab get nodes -l node-role.kubernetes.io/control-plane \
    -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}')
[[ ${#all_nodes[@]} -eq 3 && ${#site_a_nodes[@]} -eq 1 && ${#site_b_nodes[@]} -eq 1 \
    && ${#control_plane_nodes[@]} -eq 1 ]] \
    || fail "Expected exactly three lab nodes, with one worker labeled Site A and one Site B."
SITE_A_NODE="${site_a_nodes[0]}"
SITE_B_NODE="${site_b_nodes[0]}"
[[ "$SITE_A_NODE" != "${control_plane_nodes[0]}" ]] \
    || fail "Refusing failure injection: $SITE_A_NODE is labeled as a control-plane node."

check_site_distribution() {
    local deployment="$1"
    local selector="$2"
    local pod_table
    local name node ready deleting site_a_count=0 site_b_count=0 ready_count=0

    pod_table="$(kubectl_lab get pods -n "$NAMESPACE" -l "app.kubernetes.io/name=$selector" \
        -o 'custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,READY:.status.containerStatuses[0].ready,DELETING:.metadata.deletionTimestamp' \
        --no-headers)"
    while read -r name node ready deleting; do
        [[ -n "${name:-}" ]] || continue
        [[ "$deleting" == "<none>" ]] || continue
        [[ "$ready" == "true" ]] && ((ready_count += 1))
        [[ "$node" == "$SITE_A_NODE" ]] && ((site_a_count += 1))
        [[ "$node" == "$SITE_B_NODE" ]] && ((site_b_count += 1))
    done <<<"$pod_table"

    [[ $ready_count -eq 2 && $site_a_count -eq 1 && $site_b_count -eq 1 ]] \
        || fail "$deployment must have one Ready replica on each site before testing."
}

cluster_ip="$(minikube --profile "$LAB_PROFILE" ip)"
[[ -n "$cluster_ip" ]] || fail "Minikube did not return a cluster IP."

nodeport_for() {
    kubectl_lab get service "$1" -n "$NAMESPACE" -o 'jsonpath={.spec.ports[0].nodePort}'
}

hearthside_port="$(nodeport_for "$HEARTHSIDE_DEPLOYMENT")"
ridgeline_port="$(nodeport_for "$RIDGELINE_DEPLOYMENT")"
for port in "$hearthside_port" "$ridgeline_port"; do
    [[ "$port" =~ ^[0-9]+$ ]] && ((port >= 30000 && port <= 32767)) \
        || fail "A website Service did not expose a valid Kubernetes NodePort."
done

if [[ "$cluster_ip" == *:* ]]; then
    cluster_host="[$cluster_ip]"
else
    cluster_host="$cluster_ip"
fi
HEARTHSIDE_URL="http://${cluster_host}:${hearthside_port}"
RIDGELINE_URL="http://${cluster_host}:${ridgeline_port}"

verify_host_route() {
    local name="$1"
    local url="$2"
    local expected_marker="$3"
    local health_content page_content

    if ! health_content="$(curl --silent --show-error --fail --connect-timeout 2 \
        --max-time 5 "$url/healthz")"; then
        fail "Host-facing route $url is unavailable; refusing port-forward or in-cluster fallback."
    fi
    [[ "$health_content" == "ok" ]] \
        || fail "$name health endpoint returned unexpected content."
    if ! page_content="$(curl --silent --show-error --fail --connect-timeout 2 \
        --max-time 5 "$url/")"; then
        fail "Host-facing website route $url is unavailable."
    fi
    [[ "$page_content" == *"$expected_marker"* ]] \
        || fail "$url did not return the expected $name website content."
    printf 'Verified host Service route: %s %s\n' "$name" "$url"
}

verify_host_route "Hearthside Coffee" "$HEARTHSIDE_URL" "HEARTHSIDE"
verify_host_route "Ridgeline Supply" "$RIDGELINE_URL" "RIDGELINE"

python_executable="$("$SCRIPT_DIR/uv.sh" run --no-sync python -c 'import sys; print(sys.executable)')"
[[ -x "$python_executable" ]] \
    || fail "Could not resolve the project-local Python interpreter through uv."

if dashboard_port="$(kubectl_lab get service atlas-dashboard-ui -n atlas-dashboard \
    -o 'jsonpath={.spec.ports[0].nodePort}' 2>/dev/null)" \
    && [[ "$dashboard_port" =~ ^[0-9]+$ ]]; then
    printf 'Open the dashboard to observe live cluster state: http://%s:%s\n' \
        "$cluster_host" "$dashboard_port"
else
    printf 'Dashboard Service is not deployed; the tests will still run without it.\n'
fi

case "$scenario" in
    load)
        duration=60
        confirmation="Send up to $((duration * 2 * REQUESTS_PER_SECOND)) GET requests ($REQUESTS_PER_SECOND requests/second per website for ${duration}s) to both verified Service URLs?"
        ;;
    pod-loss)
        duration=180
        confirmation="Ensure one Ready replica per site (rebalance if needed), delete one Site A Hearthside pod, and run up to $((duration * 2 * REQUESTS_PER_SECOND)) GET requests ($REQUESTS_PER_SECOND requests/second per website; ${duration}s cap)?"
        ;;
    site-outage)
        duration=600
        confirmation="Ensure one Ready replica per site (rebalance if needed), stop only Site A worker $SITE_A_NODE, wait for both websites to fail over to 2/2 Ready replicas on Site B, hold it down 20s, then restart and rebalance (up to $((duration * 2 * REQUESTS_PER_SECOND)) requests; ${duration}s load cap)?"
        ;;
    all)
        duration=840
        confirmation="Run all three scenarios in sequence: baseline, pod loss, then Site A outage; restore one replica per site before failure tests if needed; up to $((duration * 2 * REQUESTS_PER_SECOND)) requests at $REQUESTS_PER_SECOND requests/second per website, and up to 14 minutes of traffic?"
        ;;
esac

if ((APPROVED_BY_COMBINED_RUN == 0)); then
    require_confirmation "$confirmation" || exit 0
else
    printf 'Using the approval from the combined test confirmation.\n'
fi

if [[ "$scenario" == "all" ]]; then
    overall_status=0
    for phase in load pod-loss site-outage; do
        printf '\n========== Combined test phase: %s ==========\n' "$phase"
        if ATLAS_LAB_TEST_APPROVED=1 "$SCRIPT_DIR/test.sh" "$phase" \
            --rate "$REQUESTS_PER_SECOND"; then
            printf 'Phase %s completed.\n' "$phase"
        else
            phase_status=$?
            printf 'Phase %s failed with exit status %s; continuing to the next guarded phase.\n' \
                "$phase" "$phase_status" >&2
            overall_status=1
        fi
    done
    exit "$overall_status"
fi

EVENT_FILE="$(mktemp "$STATE_DIR/test-event.XXXXXX")"
if [[ "$scenario" != "load" ]]; then
    STOP_FILE="$(mktemp "$STATE_DIR/test-stop.XXXXXX")"
    rm -f -- "$STOP_FILE"
fi
trap cleanup EXIT
trap on_interrupt INT
trap 'exit 143' TERM

build_load_command() {
    LOAD_COMMAND=(
        "$python_executable"
        "$SCRIPT_DIR/load_test.py"
        --hearthside-url "$HEARTHSIDE_URL"
        --ridgeline-url "$RIDGELINE_URL"
        --scenario "$scenario"
        --duration "$duration"
        --rate "$REQUESTS_PER_SECOND"
        --fault-marker "$EVENT_FILE"
    )
    if [[ -n "$STOP_FILE" ]]; then
        LOAD_COMMAND+=(--stop-file "$STOP_FILE")
    fi
    if [[ "$scenario" != "load" ]]; then
        LOAD_COMMAND+=(--require-recovery)
    fi
}

run_load() {
    local fail_on_errors="${1:-false}"
    build_load_command
    if [[ "$fail_on_errors" == "true" ]]; then
        LOAD_COMMAND+=(--fail-on-errors)
    fi
    "${LOAD_COMMAND[@]}"
}

start_background_load() {
    build_load_command
    "${LOAD_COMMAND[@]}" &
    LOAD_PID=$!
    printf 'Load generator PID: %s\n' "$LOAD_PID"
}

stop_background_load() {
    local load_status=0
    touch "$STOP_FILE"
    if wait "$LOAD_PID"; then
        load_status=0
    else
        load_status=$?
    fi
    LOAD_PID=""
    return "$load_status"
}

mark_fault_start() {
    local timestamp temporary_file
    timestamp="$(date +%s.%N)"
    temporary_file="${EVENT_FILE}.tmp"
    printf '%s\n' "$timestamp" >"$temporary_file"
    mv -f -- "$temporary_file" "$EVENT_FILE"
    printf 'Failure injection started at %s\n' "$(date --iso-8601=seconds)"
}

ready_replicas() {
    local deployment="$1"
    local replicas
    replicas="$(kubectl_lab get deployment "$deployment" -n "$NAMESPACE" \
        -o 'jsonpath={.status.readyReplicas}')"
    printf '%s' "${replicas:-0}"
}

wait_for_replicas() {
    local deployment="$1"
    local expected="$2"
    local timeout_seconds="$3"
    local started_at=$SECONDS
    local ready

    while ((SECONDS - started_at < timeout_seconds)); do
        ready="$(ready_replicas "$deployment")"
        if [[ "$ready" == "$expected" ]]; then
            printf '%s has %s/%s Ready replicas (%ss after the action).\n' \
                "$deployment" "$ready" "$expected" "$((SECONDS - started_at))"
            return 0
        fi
        sleep 2
    done
    ready="$(ready_replicas "$deployment")"
    printf 'ERROR: %s reached only %s/%s Ready replicas within %ss.\n' \
        "$deployment" "$ready" "$expected" "$timeout_seconds" >&2
    return 1
}

wait_for_pod_replacement() {
    local original_pod="$1"
    local timeout_seconds="$2"
    local started_at=$SECONDS
    local current_pod ready

    while ((SECONDS - started_at < timeout_seconds)); do
        current_pod="$(kubectl_lab get pod "$original_pod" -n "$NAMESPACE" \
            --ignore-not-found -o name)"
        ready="$(ready_replicas "$HEARTHSIDE_DEPLOYMENT")"
        if [[ -z "$current_pod" && "$ready" == "2" ]]; then
            printf 'Original pod is gone and Hearthside has 2/2 Ready replicas.\n'
            return 0
        fi
        sleep 1
    done
    printf 'ERROR: Hearthside did not replace %s and return to 2/2 Ready replicas within %ss.\n' \
        "$original_pod" "$timeout_seconds" >&2
    return 1
}

wait_for_node_not_ready() {
    local timeout_seconds="$1"
    local started_at=$SECONDS
    local ready

    while ((SECONDS - started_at < timeout_seconds)); do
        ready="$(kubectl_lab get node "$SITE_A_NODE" \
            -o 'jsonpath={.status.conditions[?(@.type=="Ready")].status}')"
        if [[ -n "$ready" && "$ready" != "True" ]]; then
            printf 'Kubernetes detected Site A worker %s after %ss.\n' \
                "$ready" "$((SECONDS - started_at))"
            return 0
        fi
        sleep 2
    done
    printf 'ERROR: Kubernetes did not report Site A worker NotReady within %ss.\n' \
        "$timeout_seconds" >&2
    return 1
}

ready_pods_on_site() {
    local selector="$1"
    local node_name="$2"
    local pod_table
    local name node ready deleting count=0
    pod_table="$(kubectl_lab get pods -n "$NAMESPACE" -l "app.kubernetes.io/name=$selector" \
        -o 'custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,READY:.status.containerStatuses[0].ready,DELETING:.metadata.deletionTimestamp' \
        --no-headers)"
    while read -r name node ready deleting; do
        [[ -n "${name:-}" ]] || continue
        if [[ "$deleting" == "<none>" && "$node" == "$node_name" && "$ready" == "true" ]]; then
            ((count += 1))
        fi
    done <<<"$pod_table"
    printf '%s' "$count"
}

wait_for_site_b_replicas() {
    local deployment="$1"
    local selector="$2"
    local expected="$3"
    local timeout_seconds="$4"
    local started_at=$SECONDS
    local ready

    while ((SECONDS - started_at < timeout_seconds)); do
        ready="$(ready_pods_on_site "$selector" "$SITE_B_NODE")"
        if [[ "$ready" == "$expected" ]]; then
            printf '%s failed over to %s/%s Ready replicas on Site B (%ss after node detection).\n' \
                "$deployment" "$ready" "$expected" "$((SECONDS - started_at))"
            return 0
        fi
        sleep 2
    done
    ready="$(ready_pods_on_site "$selector" "$SITE_B_NODE")"
    printf 'ERROR: %s reached only %s/%s Ready replicas on Site B within %ss.\n' \
        "$deployment" "$ready" "$expected" "$timeout_seconds" >&2
    return 1
}

wait_for_site_distribution() {
    local deployment="$1"
    local selector="$2"
    local timeout_seconds="$3"
    local started_at=$SECONDS
    local site_a_count site_b_count

    while ((SECONDS - started_at < timeout_seconds)); do
        site_a_count="$(ready_pods_on_site "$selector" "$SITE_A_NODE")"
        site_b_count="$(ready_pods_on_site "$selector" "$SITE_B_NODE")"
        if [[ "$site_a_count" == "1" && "$site_b_count" == "1" ]]; then
            printf '%s is balanced again: one Ready replica on each site.\n' "$deployment"
            return 0
        fi
        sleep 2
    done
    printf 'ERROR: %s did not return to one Ready replica on each site within %ss (Site A %s, Site B %s).\n' \
        "$deployment" "$timeout_seconds" "$site_a_count" "$site_b_count" >&2
    return 1
}

wait_for_no_terminating_pods() {
    local selector="$1"
    local timeout_seconds="$2"
    local started_at=$SECONDS
    local pod_table name deleting terminating

    while ((SECONDS - started_at < timeout_seconds)); do
        pod_table="$(kubectl_lab get pods -n "$NAMESPACE" -l "app.kubernetes.io/name=$selector" \
            -o 'custom-columns=NAME:.metadata.name,DELETING:.metadata.deletionTimestamp' \
            --no-headers)"
        terminating=0
        while read -r name deleting; do
            [[ -n "${name:-}" ]] || continue
            if [[ "$deleting" != "<none>" ]]; then
                terminating=1
                break
            fi
        done <<<"$pod_table"
        if ((terminating == 0)); then
            return 0
        fi
        sleep 2
    done
    printf 'ERROR: Pods for %s are still terminating after %ss.\n' \
        "$selector" "$timeout_seconds" >&2
    return 1
}

rebalance_site_distribution() {
    local deployment="$1"
    local selector="$2"
    local site_a_count site_b_count source_node target_site pod_table name node ready deleting pod_to_delete=""

    wait_for_no_terminating_pods "$selector" 60
    site_a_count="$(ready_pods_on_site "$selector" "$SITE_A_NODE")"
    site_b_count="$(ready_pods_on_site "$selector" "$SITE_B_NODE")"
    if [[ "$site_a_count" == "1" && "$site_b_count" == "1" ]]; then
        printf '%s is already balanced across both sites.\n' "$deployment"
        return 0
    fi
    if [[ "$site_a_count" == "0" && "$site_b_count" == "2" ]]; then
        source_node="$SITE_B_NODE"
        target_site="Site A"
    elif [[ "$site_a_count" == "2" && "$site_b_count" == "0" ]]; then
        source_node="$SITE_A_NODE"
        target_site="Site B"
    else
        fail "Cannot safely rebalance $deployment from Site A $site_a_count / Site B $site_b_count replicas."
    fi

    pod_table="$(kubectl_lab get pods -n "$NAMESPACE" -l "app.kubernetes.io/name=$selector" \
        -o 'custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,READY:.status.containerStatuses[0].ready,DELETING:.metadata.deletionTimestamp' \
        --no-headers)"
    while read -r name node ready deleting; do
        if [[ "$node" == "$source_node" && "$ready" == "true" && "$deleting" == "<none>" ]]; then
            pod_to_delete="$name"
            break
        fi
    done <<<"$pod_table"
    [[ -n "$pod_to_delete" ]] || fail "No Ready $deployment replica was available on $source_node to rebalance."

    printf 'Replacing replica %s on %s so the scheduler can restore the site spread to %s.\n' \
        "$pod_to_delete" "$source_node" "$target_site"
    kubectl_lab delete pod "$pod_to_delete" -n "$NAMESPACE" --wait=false
    wait_for_site_distribution "$deployment" "$selector" 180
}

ensure_site_distribution() {
    local deployment="$1"
    local selector="$2"
    local site_a_count site_b_count

    site_a_count="$(ready_pods_on_site "$selector" "$SITE_A_NODE")"
    site_b_count="$(ready_pods_on_site "$selector" "$SITE_B_NODE")"
    if [[ "$site_a_count" == "1" && "$site_b_count" == "1" ]]; then
        return 0
    fi
    printf '%s is not currently balanced (Site A %s, Site B %s); restoring one Ready replica per site before the test.\n' \
        "$deployment" "$site_a_count" "$site_b_count"
    rebalance_site_distribution "$deployment" "$selector"
    check_site_distribution "$deployment" "$selector"
}

printf 'Targets are the host-facing Minikube NodePort Services; no port-forward is used.\n'
printf 'Request rate is capped at %s requests/second per website.\n' "$REQUESTS_PER_SECOND"
printf 'Each site has up to 64 concurrent requests; the runner never exceeds the configured request rate.\n'
printf 'Both logical sites share this local Minikube cluster; this is not separate-datacenter testing.\n'

if [[ "$scenario" == "pod-loss" || "$scenario" == "site-outage" ]]; then
    ensure_site_distribution "$HEARTHSIDE_DEPLOYMENT" "$HEARTHSIDE_SELECTOR"
    ensure_site_distribution "$RIDGELINE_DEPLOYMENT" "$RIDGELINE_SELECTOR"
fi

case "$scenario" in
    load)
        run_load true
        ;;
    pod-loss)
        pod_table="$(kubectl_lab get pods -n "$NAMESPACE" -l \
            "app.kubernetes.io/name=$HEARTHSIDE_SELECTOR" \
            -o 'custom-columns=NAME:.metadata.name,NODE:.spec.nodeName,READY:.status.containerStatuses[0].ready' \
            --no-headers)"
        target_pod=""
        while read -r name node ready; do
            if [[ "$node" == "$SITE_A_NODE" && "$ready" == "true" ]]; then
                [[ -z "$target_pod" ]] || fail "More than one Ready Hearthside pod was found on Site A."
                target_pod="$name"
            fi
        done <<<"$pod_table"
        [[ -n "$target_pod" ]] || fail "No Ready Hearthside pod was found on Site A."

        start_background_load
        sleep 10
        mark_fault_start
        deletion_started=$SECONDS
        kubectl_lab delete pod "$target_pod" -n "$NAMESPACE" --wait=false
        printf 'Requested deletion of Hearthside pod %s on Site A.\n' "$target_pod"
        printf 'Hearthside Deployment reports %s/2 Ready replicas immediately after the delete request.\n' \
            "$(ready_replicas "$HEARTHSIDE_DEPLOYMENT")"
        wait_for_pod_replacement "$target_pod" 150
        printf 'Hearthside replacement readiness time: %ss.\n' "$((SECONDS - deletion_started))"
        wait_for_replicas "$RIDGELINE_DEPLOYMENT" 2 30
        check_site_distribution "$HEARTHSIDE_DEPLOYMENT" "$HEARTHSIDE_SELECTOR"
        check_site_distribution "$RIDGELINE_DEPLOYMENT" "$RIDGELINE_SELECTOR"
        sleep 18
        stop_background_load
        printf 'Pod-loss scenario complete. Request failures and sustained recovery are in the report above.\n'
        ;;
    site-outage)
        start_background_load
        sleep 10
        mark_fault_start
        NODE_STOPPED=1
        outage_started=$SECONDS
        minikube --profile "$LAB_PROFILE" node stop "$SITE_A_NODE"
        wait_for_node_not_ready 300
        kubectl_lab wait --for=condition=Ready "node/$SITE_B_NODE" --timeout=2s >/dev/null
        printf 'Waiting up to 120s for both websites to fail over to Site B.\n'
        wait_for_site_b_replicas "$HEARTHSIDE_DEPLOYMENT" "$HEARTHSIDE_SELECTOR" 2 120
        wait_for_site_b_replicas "$RIDGELINE_DEPLOYMENT" "$RIDGELINE_SELECTOR" 2 120
        printf 'Holding Site A down for 20 seconds after failover completes.\n'
        sleep 20
        node_start_started=$SECONDS
        minikube --profile "$LAB_PROFILE" node start "$SITE_A_NODE"
        kubectl_lab wait --for=condition=Ready "node/$SITE_A_NODE" --timeout=180s
        NODE_STOPPED=0
        printf 'Site A worker returned to Ready after %ss from restart.\n' \
            "$((SECONDS - node_start_started))"
        printf 'Time from outage injection until Site A worker Ready: %ss.\n' \
            "$((SECONDS - outage_started))"
        wait_for_replicas "$HEARTHSIDE_DEPLOYMENT" 2 180
        wait_for_replicas "$RIDGELINE_DEPLOYMENT" 2 180
        rebalance_site_distribution "$HEARTHSIDE_DEPLOYMENT" "$HEARTHSIDE_SELECTOR"
        rebalance_site_distribution "$RIDGELINE_DEPLOYMENT" "$RIDGELINE_SELECTOR"
        check_site_distribution "$HEARTHSIDE_DEPLOYMENT" "$HEARTHSIDE_SELECTOR"
        check_site_distribution "$RIDGELINE_DEPLOYMENT" "$RIDGELINE_SELECTOR"
        printf 'Time from outage injection until placement was restored: %ss.\n' \
            "$((SECONDS - outage_started))"
        printf 'Website pod placement after worker recovery:\n'
        kubectl_lab get pods -n "$NAMESPACE" -l app.kubernetes.io/part-of=atlas-lab -o wide
        sleep 18
        stop_background_load
        printf 'Site-outage scenario complete. Request failures and sustained recovery are in the report above.\n'
        ;;
esac
