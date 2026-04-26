#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

"${ROOT_DIR}/infra/bootstrap/down.sh"

require_cmd docker

images=(
  "mesh-loop/checkout:${SAMPLE_APP_VERSION}"
  "mesh-loop/pricing:${SAMPLE_APP_VERSION}"
  "mesh-loop/inventory:${SAMPLE_APP_VERSION}"
  "mesh-loop/portal-api:${PORTAL_API_VERSION}"
  "mesh-loop/portal-web:${PORTAL_WEB_VERSION}"
)

for image in "${images[@]}"; do
  if docker image inspect "${image}" >/dev/null 2>&1; then
    log "Removing local image ${image}"
    docker image rm "${image}" >/dev/null
  else
    log "Local image ${image} is already absent"
  fi
done

while IFS= read -r volume; do
  [[ -z "${volume}" ]] && continue
  log "Removing Docker volume ${volume}"
  docker volume rm "${volume}" >/dev/null || true
done < <(docker volume ls --format '{{.Name}}' | grep -E '^mesh-loop' || true)

rm -rf "${ROOT_DIR}/.demo"
