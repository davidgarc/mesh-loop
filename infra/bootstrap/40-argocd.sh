#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase3_cmds
ensure_docker_running

if ! kind_cluster_exists mgmt; then
  die "Kind cluster mgmt does not exist; run infra/bootstrap/00-kind.sh first"
fi

export_kind_kubeconfig mgmt
wait_for_cluster_ready mgmt

log "Installing Argo CD ${ARGOCD_VERSION} into kind-mgmt"
kubectl --context kind-mgmt create namespace "${ARGOCD_NAMESPACE}" \
  --dry-run=client \
  -o yaml \
  | kubectl --context kind-mgmt apply -f -

kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" apply \
  --server-side \
  --force-conflicts \
  -f "${ARGOCD_MANIFEST_URL}"

current_insecure="$(
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get configmap argocd-cmd-params-cm \
    -o jsonpath='{.data.server\.insecure}' 2>/dev/null || true
)"

if [[ "${current_insecure}" != "true" ]]; then
  log "Configuring Argo CD server for local HTTP access"
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" patch configmap argocd-cmd-params-cm \
    --type merge \
    -p '{"data":{"server.insecure":"true"}}' >/dev/null
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" rollout restart deployment/argocd-server >/dev/null
else
  log "Argo CD server local HTTP setting already configured"
fi

log "Tuning Argo CD repo-server probes for local Docker resume latency"
kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" patch deployment argocd-repo-server \
  --type json \
  -p '[
    {"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/timeoutSeconds","value":15},
    {"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/failureThreshold","value":6},
    {"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/timeoutSeconds","value":5},
    {"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/failureThreshold","value":6}
  ]' >/dev/null

log "Waiting for Argo CD controllers and API to become available"
kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" wait \
  --for=condition=Available \
  deployment --all \
  --timeout=300s

kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" rollout status \
  statefulset/argocd-application-controller \
  --timeout=300s

log "Argo CD ${ARGOCD_VERSION} is ready"
