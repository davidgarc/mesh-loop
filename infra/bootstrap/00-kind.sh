#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase1_cmds
ensure_docker_running

for cluster in "${CLUSTERS[@]}"; do
  ensure_docker_network "${cluster}"
done

for cluster in "${CLUSTERS[@]}"; do
  network="$(cluster_network "${cluster}")"
  config="${ROOT_DIR}/infra/kind/${cluster}.yaml"

  if kind_cluster_exists "${cluster}"; then
    log "Kind cluster ${cluster} already exists"
    start_kind_node_containers "${cluster}"
  else
    log "Creating Kind cluster ${cluster} on Docker network ${network} with ${KIND_NODE_IMAGE}"
    KIND_EXPERIMENTAL_DOCKER_NETWORK="${network}" kind create cluster \
      --name "${cluster}" \
      --config "${config}"
  fi

  export_kind_kubeconfig "${cluster}"
  wait_for_cluster_ready "${cluster}"
done

log "Kind clusters are ready: ${CLUSTERS[*]}"
