#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase1_cmds
ensure_docker_running

for cluster in "${CLUSTERS[@]}"; do
  if kind_cluster_exists "${cluster}"; then
    start_kind_node_containers "${cluster}"
    wait_for_cluster_ready "${cluster}"
  else
    warn "Kind cluster ${cluster} does not exist; run make up first"
  fi
done
