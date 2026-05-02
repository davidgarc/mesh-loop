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

log "Allowing Argo CD to manage Endpoints / EndpointSlice resources (default upstream excludes them)"
# The upstream argocd-cm excludes Endpoints + EndpointSlice from sync. We need
# them so the ingress-bridges namespace can route to east-cluster LoadBalancer
# IPs. Keep every other default exclusion intact.
kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get configmap argocd-cm -o json \
  | python3 -c '
import json, sys
cm = json.load(sys.stdin)
exclusions = """### Internal Kubernetes resources excluded reduce the number of watched events
- apiGroups:
  - coordination.k8s.io
  kinds:
  - Lease
### Internal Kubernetes Authz/Authn resources excluded reduce the number of watched events
- apiGroups:
  - authentication.k8s.io
  - authorization.k8s.io
  kinds:
  - SelfSubjectReview
  - TokenReview
  - LocalSubjectAccessReview
  - SelfSubjectAccessReview
  - SelfSubjectRulesReview
  - SubjectAccessReview
### Intermediate Certificate Request excluded reduce the number of watched events
- apiGroups:
  - certificates.k8s.io
  kinds:
  - CertificateSigningRequest
- apiGroups:
  - cert-manager.io
  kinds:
  - CertificateRequest
### Cilium internal resources excluded reduce the number of watched events and UI Clutter
- apiGroups:
  - cilium.io
  kinds:
  - CiliumIdentity
  - CiliumEndpoint
  - CiliumEndpointSlice
### Kyverno intermediate and reporting resources excluded reduce the number of watched events and improve performance
- apiGroups:
  - kyverno.io
  - reports.kyverno.io
  - wgpolicyk8s.io
  kinds:
  - PolicyReport
  - ClusterPolicyReport
  - EphemeralReport
  - ClusterEphemeralReport
  - AdmissionReport
  - ClusterAdmissionReport
  - BackgroundScanReport
  - ClusterBackgroundScanReport
  - UpdateRequest
"""
cm.setdefault("data", {})["resource.exclusions"] = exclusions
print(json.dumps(cm))
' \
  | kubectl --context kind-mgmt apply -f - >/dev/null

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
