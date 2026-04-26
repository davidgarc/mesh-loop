#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase3_cmds
ensure_docker_running

for cluster in "${CLUSTERS[@]}"; do
  if ! kind_cluster_exists "${cluster}"; then
    die "Kind cluster ${cluster} does not exist; run infra/bootstrap/00-kind.sh first"
  fi
done

export_kind_kubeconfig mgmt
for cluster in east west; do
  export_kind_kubeconfig "${cluster}"
done

for network_cluster in east west; do
  network="$(cluster_network "${network_cluster}")"
  while IFS= read -r container; do
    connect_container_to_network "${container}" "${network}"
  done < <(kind_node_containers mgmt)
done

for source_cluster in east west; do
  for network_cluster in east west; do
    if [[ "${source_cluster}" == "${network_cluster}" ]]; then
      continue
    fi
    network="$(cluster_network "${network_cluster}")"
    while IFS= read -r container; do
      connect_container_to_network "${container}" "${network}"
    done < <(kind_node_containers "${source_cluster}")
  done
done

for cluster in "${CLUSTERS[@]}"; do
  ensure_kind_node_ip "${cluster}"
  wait_for_cluster_ready "${cluster}"
done

for cluster in east west; do
  context="$(kind_context "${cluster}")"
  server_ip="$(cluster_api_server_ip "${cluster}")"
  server="https://${server_ip}:6443"

  log "Ensuring Argo CD manager service account on ${context}"
  kubectl --context "${context}" apply -f - <<'YAML'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: argocd-manager
  namespace: kube-system
---
apiVersion: v1
kind: Secret
metadata:
  name: argocd-manager-token
  namespace: kube-system
  annotations:
    kubernetes.io/service-account.name: argocd-manager
type: kubernetes.io/service-account-token
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: argocd-manager-cluster-admin
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: argocd-manager
    namespace: kube-system
YAML

  token=""
  ca_data=""
  for _ in {1..60}; do
    token="$(kubectl --context "${context}" -n kube-system get secret argocd-manager-token -o jsonpath='{.data.token}' 2>/dev/null || true)"
    ca_data="$(kubectl --context "${context}" -n kube-system get secret argocd-manager-token -o jsonpath='{.data.ca\.crt}' 2>/dev/null || true)"
    if [[ -n "${token}" && -n "${ca_data}" ]]; then
      break
    fi
    sleep 1
  done

  if [[ -z "${token}" || -z "${ca_data}" ]]; then
    die "service account token for ${cluster} was not populated"
  fi

  bearer_token="$(printf '%s' "${token}" | base64 --decode)"

  log "Registering ${cluster} with Argo CD at ${server}"
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" apply -f - <<YAML
apiVersion: v1
kind: Secret
metadata:
  name: argocd-cluster-${cluster}
  namespace: ${ARGOCD_NAMESPACE}
  labels:
    argocd.argoproj.io/secret-type: cluster
    mesh-loop.dev/cluster-role: workload
    mesh-loop.dev/platform-enabled: "true"
type: Opaque
stringData:
  name: ${cluster}
  server: ${server}
  config: |
    {
      "bearerToken": "${bearer_token}",
      "tlsClientConfig": {
        "insecure": false,
        "caData": "${ca_data}"
      }
    }
YAML
done

log "Registered workload clusters with Argo CD: east west"
