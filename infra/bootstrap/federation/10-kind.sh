#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

"${ROOT_DIR}/infra/bootstrap/federation/00-preflight.sh"

for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  federation_ensure_network "${cluster}"
done

for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  network="$(federation_cluster_network "${cluster}")"
  config="${ROOT_DIR}/infra/kind/federation/${cluster}.yaml"

  if federation_kind_cluster_exists "${cluster}"; then
    federation_log "Kind cluster ${cluster} already exists and passed preflight"
    federation_start_cluster_container "${cluster}"
  else
    federation_log "Creating Kind cluster ${cluster} on ${network} with pinned Kubernetes ${FEDERATION_KUBERNETES_VERSION}"
    KIND_EXPERIMENTAL_DOCKER_NETWORK="${network}" kind create cluster \
      --name "${cluster}" \
      --image "${FEDERATION_NODE_IMAGE}" \
      --config "${config}" \
      --wait 300s
  fi

  kind export kubeconfig --name "${cluster}" >/dev/null
  federation_wait_for_cluster_ready "${cluster}"
done

federation_log "Five-cluster P1 topology is Ready: ${FEDERATION_CLUSTERS[*]}"
federation_log 'P1 stops here: no PKI, Istio, remote secrets, federation routes, or authorization were installed'
