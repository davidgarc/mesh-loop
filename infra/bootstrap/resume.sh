#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase1_cmds
ensure_docker_running

wait_for_application() {
  local app="$1"
  local sync_status=""
  local health_status=""

  for _ in {1..180}; do
    sync_status="$(
      kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" \
        -o jsonpath='{.status.sync.status}' 2>/dev/null || true
    )"
    health_status="$(
      kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" \
        -o jsonpath='{.status.health.status}' 2>/dev/null || true
    )"
    if [[ "${sync_status}" == "Synced" && "${health_status}" == "Healthy" ]]; then
      log "Application ${app} is Synced and Healthy"
      return 0
    fi
    sleep 2
  done

  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" describe application "${app}" || true
  die "application ${app} did not become healthy; sync=${sync_status:-unset} health=${health_status:-unset}"
}

restart_kiali_after_remote_secret_refresh() {
  local cluster
  local context

  for cluster in east west; do
    context="$(kind_context "${cluster}")"
    if ! kubectl --context "${context}" -n istio-system get deployment kiali >/dev/null 2>&1; then
      continue
    fi

    log "Restarting Kiali on ${context} after remote secret refresh"
    kubectl --context "${context}" -n istio-system delete pod \
      -l app.kubernetes.io/name=kiali \
      --wait=false >/dev/null 2>&1 || true
    kubectl --context "${context}" -n istio-system rollout status \
      deployment/kiali --timeout=300s
  done
}

for cluster in "${CLUSTERS[@]}"; do
  if kind_cluster_exists "${cluster}"; then
    start_kind_node_containers "${cluster}"
    export_kind_kubeconfig "${cluster}"
    wait_for_cluster_ready "${cluster}"
  else
    warn "Kind cluster ${cluster} does not exist; run make up first"
  fi
done

if kind_cluster_exists mgmt; then
  "${ROOT_DIR}/infra/bootstrap/50-register-clusters.sh"
  "${ROOT_DIR}/infra/bootstrap/55-istio-remote-secrets.sh"
  "${ROOT_DIR}/infra/bootstrap/60-root-app.sh"
  wait_for_application east-remote-secrets
  wait_for_application west-remote-secrets
  restart_kiali_after_remote_secret_refresh
fi

if [[ -f "${ROOT_DIR}/.demo/enabled" ]]; then
  "${ROOT_DIR}/infra/bootstrap/demo-links.sh" start
fi
