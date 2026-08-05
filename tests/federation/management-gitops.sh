#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=../../infra/bootstrap/federation/gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

fail() {
  printf 'FAIL federation management GitOps: %s\n' "$*" >&2
  exit 1
}

for command_name in docker git jq kubectl rg; do
  federation_require_cmd "${command_name}"
done

[[ -d "$(federation_gitops_worktree)/.git" ]] || fail 'runtime Git worktree is absent'
revision="$(federation_gitops_current_revision)"
[[ "${revision}" =~ ^[0-9a-f]{40}$ ]] || fail 'runtime Git revision is not immutable'
federation_gitops_assert_revision "${revision}" || fail "Argo Applications are not uniformly healthy/synced at ${revision}"

[[ -z "$(kubectl --context kind-mgmt get namespace istio-system --ignore-not-found -o name)" ]] || \
  fail 'mgmt contains Istio'
[[ "$(kubectl --context kind-mgmt get secrets -A -l 'istio/multiCluster=true' -o json | jq '.items | length')" == '0' ]] || \
  fail 'mgmt contains a mesh-discovery credential'
[[ "$(kubectl --context kind-mgmt -n argocd get secrets -l 'argocd.argoproj.io/secret-type=cluster,mesh-loop.dev/profile=federation' -o json | jq '.items | length')" == '4' ]] || \
  fail 'mgmt does not contain exactly four federation management cluster credentials'
[[ "$(kubectl --context kind-mgmt -n mesh-git get deployment -l app.kubernetes.io/name=federation-gitea -o json | jq '.items | length')" == '1' ]] || \
  fail 'target runtime Git is absent'

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  context="kind-${cluster}"
  identity='system:serviceaccount:kube-system:federation-argocd-manager'
  kubectl --context "${context}" -n istio-system auth can-i get configmap/istio --as "${identity}" | grep -Fxq yes || \
    fail "${cluster} manager cannot reconcile the exact mesh ConfigMap"
  for denied in \
    'get secrets -n istio-system' \
    'create secrets -n istio-system' \
    'create clusterrolebindings.rbac.authorization.k8s.io' \
    'update nodes' \
    'create namespaces'; do
    # Word splitting is intentional for the fixed, non-user-controlled audit matrix.
    # shellcheck disable=SC2086
    result="$(kubectl --context "${context}" auth can-i ${denied} --as "${identity}" 2>/dev/null || true)"
    [[ "${result}" == 'no' ]] || fail "${cluster} manager unexpectedly may ${denied}"
  done
  names="$(kubectl --context "${context}" -n istio-system get secrets -l 'istio/multiCluster=true' -o json | \
    jq -r '[.items[].metadata.name] | sort | join(" ")')"
  [[ "${names}" == "istio-remote-secret-$(federation_cluster_peer "${cluster}")" ]] || \
    fail "${cluster} same-domain discovery credential inventory drifted"
  kubectl --context "${context}" -n istio-system get \
    "secret/istio-remote-secret-$(federation_cluster_peer "${cluster}")" -o json | \
    jq -e '.metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"] == null' >/dev/null || \
    fail "${cluster} discovery credential is copied into a metadata annotation"
done

for cluster in b01-a b01-b; do
  identity='system:serviceaccount:kube-system:federation-argocd-manager'
  result="$(kubectl --context "kind-${cluster}" -n pricing auth can-i create authorizationpolicies.security.istio.io \
    --as "${identity}" 2>/dev/null || true)"
  [[ "${result}" == 'no' ]] || fail "${cluster} manager may create B02-owned authorization"
done
for cluster in b02-a b02-b; do
  identity='system:serviceaccount:kube-system:federation-argocd-manager'
  kubectl --context "kind-${cluster}" -n pricing auth can-i create authorizationpolicies.security.istio.io \
    --as "${identity}" | grep -Fxq yes || fail "${cluster} manager cannot reconcile B02-owned authorization"
done

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  network="$(federation_cluster_network "${cluster}")"
  federation_node_attached_to_network mgmt-control-plane "${network}" || \
    fail "mgmt lacks management API reachability to ${cluster}"
done
for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  ! federation_node_attached_to_network mgmt-control-plane "$(federation_p3_edge_network "${owner}")" || \
    fail "mgmt is attached to the application transit edge for ${owner}"
done

printf 'PASS federation management GitOps: runtime Git and four Argo Applications at %s; scoped management credentials; mgmt remains key-free, mesh-free, and outside application transit\n' "${revision}"
