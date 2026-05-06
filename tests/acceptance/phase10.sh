#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

cd "${ROOT_DIR}"

pass() {
  printf 'PASS %s\n' "$*"
}

fail() {
  printf 'FAIL %s\n' "$*" >&2
  exit 1
}

wait_for_dashboard_configmap() {
  local cluster="$1"

  for _ in {1..90}; do
    if kubectl --context "kind-${cluster}" -n observability get configmap mesh-loop-phase10-dashboards \
      >/dev/null 2>&1; then
      pass "${cluster} Grafana Phase 10 dashboards are provisioned"
      return 0
    fi
    sleep 2
  done

  fail "${cluster} Grafana Phase 10 dashboards were not provisioned"
}

make demo-failover
wait_for_dashboard_configmap east
wait_for_dashboard_configmap west

MESH_LOOP_SKIP_UP=1 SHIFT_SAMPLE_CALLS="${SHIFT_SAMPLE_CALLS:-80}" make demo-shift-90-10
MESH_LOOP_SKIP_UP=1 SHIFT_SAMPLE_CALLS="${SHIFT_SAMPLE_CALLS:-80}" make demo-shift-50-50
MESH_LOOP_SKIP_UP=1 SHIFT_SAMPLE_CALLS="${SHIFT_SAMPLE_CALLS:-80}" make demo-shift-0-100

pass "phase10 failover and waypoint traffic-shift demos"
