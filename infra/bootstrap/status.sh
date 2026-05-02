#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase1_cmds
ensure_docker_running

GREEN='\033[32m'
RED='\033[31m'
YELLOW='\033[33m'
DIM='\033[2m'
RESET='\033[0m'
if [[ ! -t 1 || "${NO_COLOR:-0}" == "1" ]]; then
  GREEN=''
  RED=''
  YELLOW=''
  DIM=''
  RESET=''
fi

mark_ok() {
  printf '%b%s%b' "${GREEN}" "$1" "${RESET}"
}

mark_warn() {
  printf '%b%s%b' "${YELLOW}" "$1" "${RESET}"
}

mark_bad() {
  printf '%b%s%b' "${RED}" "$1" "${RESET}"
}

clusters_present() {
  local missing=0
  for cluster in "${CLUSTERS[@]}"; do
    if ! kind_cluster_exists "${cluster}"; then
      missing=1
    fi
  done
  return "${missing}"
}

# 1) Argo CD app sync
argocd_summary() {
  if ! kind_cluster_exists mgmt; then
    printf 'argocd        %s mgmt cluster missing\n' "$(mark_bad 'X')"
    return
  fi

  local total synced healthy
  total="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get applications --no-headers 2>/dev/null | wc -l | tr -d ' ')"
  if [[ "${total}" == "0" ]]; then
    printf 'argocd        %s no Applications registered\n' "$(mark_bad 'X')"
    return
  fi
  synced="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get applications -o jsonpath='{range .items[?(@.status.sync.status=="Synced")]}{.metadata.name}{"\n"}{end}' 2>/dev/null | wc -l | tr -d ' ')"
  healthy="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get applications -o jsonpath='{range .items[?(@.status.health.status=="Healthy")]}{.metadata.name}{"\n"}{end}' 2>/dev/null | wc -l | tr -d ' ')"

  local mark
  if [[ "${synced}" == "${total}" && "${healthy}" == "${total}" ]]; then
    mark="$(mark_ok 'OK')"
  elif [[ "${synced}" == "${total}" || "${healthy}" == "${total}" ]]; then
    mark="$(mark_warn '..')"
  else
    mark="$(mark_bad 'X ')"
  fi
  printf 'argocd        %s %s/%s synced  %s/%s healthy\n' "${mark}" "${synced}" "${total}" "${healthy}" "${total}"
}

# 2) Ambient namespaces per cluster
ambient_summary() {
  local cluster ctx count gw_status
  for cluster in east west; do
    ctx="$(kind_context "${cluster}")"
    if ! kind_cluster_exists "${cluster}"; then
      printf '%-13s %s missing\n' "${cluster}" "$(mark_bad 'X')"
      continue
    fi
    count="$(kubectl --context "${ctx}" get namespace -l istio.io/dataplane-mode=ambient --no-headers 2>/dev/null | wc -l | tr -d ' ')"
    gw_status="$(kubectl --context "${ctx}" -n istio-system get gateway istio-eastwestgateway -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}' 2>/dev/null || true)"
    local gw_mark
    if [[ "${gw_status}" == "True" ]]; then
      gw_mark="$(mark_ok 'OK')"
    else
      gw_mark="$(mark_bad 'X ')"
    fi
    local count_mark
    if [[ "${count}" -gt 0 ]]; then
      count_mark="$(mark_ok 'OK')"
    else
      count_mark="$(mark_warn '..')"
    fi
    printf '%-13s %s %s ambient namespaces  ew-gateway %s\n' "${cluster}" "${count_mark}" "${count}" "${gw_mark}"
  done
}

# 3) Portal DB
portal_summary() {
  if ! kind_cluster_exists mgmt; then
    return
  fi
  if ! kubectl --context kind-mgmt -n portal get deployment portal-api >/dev/null 2>&1; then
    printf 'portal        %s portal-api not deployed\n' "$(mark_bad 'X')"
    return
  fi
  local result
  result="$(kubectl --context kind-mgmt -n portal exec deployment/portal-api -- \
    python -c 'import sqlite3
c = sqlite3.connect("/data/portal.db")
apps = c.execute("select count(*) from apps").fetchone()[0]
reqs = c.execute("select count(*) from access_requests").fetchone()[0]
pending = c.execute("select count(*) from access_requests where status=\"PENDING\"").fetchone()[0]
approved = c.execute("select count(*) from access_requests where status=\"APPROVED\"").fetchone()[0]
print(f"{apps} {reqs} {pending} {approved}")' 2>/dev/null || true)"

  if [[ -z "${result}" ]]; then
    printf 'portal        %s db unreadable\n' "$(mark_bad 'X')"
    return
  fi
  read -r apps reqs pending approved <<<"${result}"
  printf 'portal        %s %s apps  %s requests (pending=%s, approved=%s)\n' \
    "$(mark_ok 'OK')" "${apps}" "${reqs}" "${pending}" "${approved}"
}

# 4) Demo URL reachability
url_summary() {
  if ! kind_cluster_exists mgmt; then
    return
  fi

  local entries=(
    "portal.mesh.local /"
    "argocd.mesh.local /"
    "kiali.mesh.local /kiali/"
    "grafana.mesh.local /login"
  )
  local pass=0 fail=0 dead=()
  for entry in "${entries[@]}"; do
    local host path code
    host="${entry%% *}"
    path="${entry#* }"
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 -H "Host: ${host}" "http://127.0.0.1${path}" 2>/dev/null || true)"
    if [[ "${code}" == "200" || "${code}" == "302" ]]; then
      pass=$((pass + 1))
    else
      fail=$((fail + 1))
      dead+=("${host}=${code:-timeout}")
    fi
  done

  local mark
  if [[ "${fail}" == "0" ]]; then
    mark="$(mark_ok 'OK')"
    printf 'demo URLs     %s 4/4 reachable\n' "${mark}"
  else
    mark="$(mark_bad 'X ')"
    printf 'demo URLs     %s %s/4 reachable (down: %s)\n' "${mark}" "${pass}" "${dead[*]}"
  fi
}

# 5) Traffic-gen rate (last 60s, from east Prometheus)
traffic_summary() {
  if ! kind_cluster_exists east; then
    return
  fi

  local prom_ip rate
  # Reach east Prometheus by ClusterIP from inside mgmt-control-plane (which is on mesh-east network).
  prom_ip="$(kubectl --context kind-east -n observability get svc kube-prometheus-stack-prometheus -o jsonpath='{.spec.clusterIP}' 2>/dev/null || true)"
  if [[ -z "${prom_ip}" ]]; then
    printf 'traffic-gen   %s prometheus not reachable\n' "$(mark_warn '..')"
    return
  fi
  # Run the curl from the east-worker container which is on mesh-east subnet.
  rate="$(docker exec east-worker curl -fsS --max-time 3 \
    "http://${prom_ip}:9090/api/v1/query?query=sum(rate(istio_tcp_connections_opened_total%7Bsource_workload%3D%22traffic-gen%22%7D%5B1m%5D))" \
    2>/dev/null \
    | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
    r = d.get("data", {}).get("result", [])
    if not r:
        print("0")
    else:
        v = float(r[0]["value"][1])
        print(f"{v:.2f}")
except Exception:
    print("?")' 2>/dev/null || true)"

  local mark
  if [[ -z "${rate}" || "${rate}" == "?" ]]; then
    printf 'traffic-gen   %s prometheus query failed\n' "$(mark_warn '..')"
    return
  fi
  if [[ "${rate}" == "0" || "${rate}" == "0.00" ]]; then
    mark="$(mark_warn '..')"
  else
    mark="$(mark_ok 'OK')"
  fi
  printf 'traffic-gen   %s %s conn/s opened from east checkout fan-out\n' "${mark}" "${rate}"
}

if ! clusters_present; then
  printf '%bclusters not all up. Run `make up` first.%b\n' "${RED}" "${RESET}"
fi

argocd_summary
ambient_summary
portal_summary
url_summary
traffic_summary

if [[ "${VERBOSE:-0}" == "1" ]]; then
  printf '\n%bDetailed view (VERBOSE=1)%b\n' "${DIM}" "${RESET}"
  for cluster in "${CLUSTERS[@]}"; do
    if ! kind_cluster_exists "${cluster}"; then continue; fi
    printf '\n[%s]\n' "${cluster}"
    kubectl --context "$(kind_context "${cluster}")" get nodes
    if [[ "${cluster}" == "mgmt" ]]; then
      kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get applications -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.sync.status}/{.status.health.status}{"\n"}{end}' 2>/dev/null | sort
    fi
  done
fi
