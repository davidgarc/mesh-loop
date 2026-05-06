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

wait_for_http() {
  local url="$1"

  for _ in {1..60}; do
    if curl -fsSL "${url}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

assert_scene_zero() {
  local app_count
  local request_count
  local policies

  app_count="$(
    kubectl --context kind-mgmt -n portal exec deployment/portal-api -- \
      python -c 'import sqlite3; print(sqlite3.connect("/data/portal.db").execute("select count(*) from apps").fetchone()[0])'
  )"
  request_count="$(
    kubectl --context kind-mgmt -n portal exec deployment/portal-api -- \
      python -c 'import sqlite3; print(sqlite3.connect("/data/portal.db").execute("select count(*) from access_requests").fetchone()[0])'
  )"
  [[ "${app_count}" == "5" ]] || fail "expected 5 scene-zero apps, got ${app_count}"
  [[ "${request_count}" == "0" ]] || fail "expected 0 access requests, got ${request_count}"
  pass "portal DB is scene zero"

  policies="$(
    kubectl --context kind-east -n pricing get authorizationpolicy \
      -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
      sort | tr '\n' ' '
  )"
  [[ "${policies}" == "allow-pricing-waypoint default-deny waypoint-default-deny " ]] || fail "unexpected east pricing policies: ${policies}"
  policies="$(
    kubectl --context kind-west -n pricing get authorizationpolicy \
      -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
      sort | tr '\n' ' '
  )"
  [[ "${policies}" == "allow-pricing-waypoint default-deny waypoint-default-deny " ]] || fail "unexpected west pricing policies: ${policies}"
  pass "pricing policies are scene zero"
}

wait_for_ingress_host() {
  local hostname="$1"
  local path="${2:-/}"

  for _ in {1..60}; do
    if curl -fsSL --max-time 3 -H "Host: ${hostname}" "http://127.0.0.1${path}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

assert_demo_links() {
  wait_for_ingress_host "portal.mesh.local" || fail "portal ingress is not reachable"
  wait_for_ingress_host "argocd.mesh.local" || fail "Argo CD ingress is not reachable"
  wait_for_ingress_host "kiali.mesh.local" "/kiali/" || fail "Kiali ingress is not reachable"
  wait_for_ingress_host "grafana.mesh.local" "/login" || fail "Grafana ingress is not reachable"
  pass "demo ingress hostnames are reachable"
}

assert_no_docker_artifacts() {
  local artifacts=""

  artifacts+="$(
    docker ps -a --format '{{.Names}}' |
      grep -E '^(mgmt|east|west)-(control-plane|worker)$' || true
  )"
  artifacts+="$(
    docker network ls --format '{{.Name}}' |
      grep -E '^mesh-(mgmt|east|west)$' || true
  )"
  artifacts+="$(
    docker image ls --format '{{.Repository}}:{{.Tag}}' |
      grep -E '^mesh-loop/' || true
  )"
  artifacts+="$(
    docker volume ls --format '{{.Name}}' |
      grep -E '^mesh-loop' || true
  )"

  if [[ -n "${artifacts}" ]]; then
    printf '%s\n' "${artifacts}" >&2
    fail "mesh-loop Docker artifacts remain after nuke"
  fi

  docker system df
  pass "nuke removed mesh-loop Docker artifacts"
}

make up
MESH_LOOP_SKIP_HOSTS=1 make demo
assert_demo_links
make reset-demo
assert_scene_zero
make pause
sleep 60
make resume
assert_demo_links
assert_scene_zero
make nuke
assert_no_docker_artifacts

pass "phase11 lifecycle polish"
