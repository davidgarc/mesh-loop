#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase1_cmds
ensure_docker_running

"${ROOT_DIR}/infra/bootstrap/demo-links.sh" stop
"${ROOT_DIR}/infra/bootstrap/demo-links.sh" hosts-remove
rm -f "${ROOT_DIR}/.demo/enabled"

for cluster in west east mgmt; do
  if kind_cluster_exists "${cluster}"; then
    log "Deleting Kind cluster ${cluster}"
    kind delete cluster --name "${cluster}"
  else
    log "Kind cluster ${cluster} is already absent"
  fi
done

for cluster in west east mgmt; do
  network="$(cluster_network "${cluster}")"
  if docker_network_exists "${network}"; then
    log "Removing Docker network ${network}"
    docker network rm "${network}" >/dev/null
  else
    log "Docker network ${network} is already absent"
  fi
done
