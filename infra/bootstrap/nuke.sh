#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

"${ROOT_DIR}/infra/bootstrap/down.sh"

require_cmd docker

for app in checkout pricing inventory; do
  image="mesh-loop/${app}:${SAMPLE_APP_VERSION}"
  if docker image inspect "${image}" >/dev/null 2>&1; then
    log "Removing local sample image ${image}"
    docker image rm "${image}" >/dev/null
  else
    log "Local sample image ${image} is already absent"
  fi
done
