#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase3_cmds

export_kind_kubeconfig mgmt

kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" wait \
  --for=condition=Available \
  deployment/argocd-server \
  --timeout=180s

log "Applying Argo CD root app-of-apps"
kubectl --context kind-mgmt apply -f "${ROOT_DIR}/gitops/argocd/root-app.yaml"

log "Requesting hard refresh for mesh-loop Argo CD applications"
kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" annotate applications.argoproj.io \
  -l app.kubernetes.io/part-of=mesh-loop \
  argocd.argoproj.io/refresh=hard \
  --overwrite >/dev/null || true

for _ in {1..180}; do
  sync_status="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application mesh-loop-root -o jsonpath='{.status.sync.status}' 2>/dev/null || true)"
  health_status="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application mesh-loop-root -o jsonpath='{.status.health.status}' 2>/dev/null || true)"

  if [[ "${sync_status}" == "Synced" && "${health_status}" == "Healthy" ]]; then
    log "Root app is Synced and Healthy"
    exit 0
  fi

  sleep 2
done

kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" describe application mesh-loop-root || true
die "root app did not become Synced and Healthy; sync=${sync_status:-unset} health=${health_status:-unset}"
