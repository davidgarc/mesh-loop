#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_cmd docker
ensure_docker_running

"${ROOT_DIR}/infra/bootstrap/demo-links.sh" stop

for cluster in "${CLUSTERS[@]}"; do
  while IFS= read -r container; do
    if container_running "${container}"; then
      log "Stopping ${container}"
      docker stop "${container}" >/dev/null
    else
      log "${container} is already stopped or missing"
    fi
  done < <(kind_node_containers "${cluster}")
done
