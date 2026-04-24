#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase1_cmds
ensure_docker_running

build_sample_app() {
  local app="$1"
  local image="mesh-loop/${app}:${SAMPLE_APP_VERSION}"

  log "Building sample app image ${image}"
  docker build \
    --label "org.opencontainers.image.source=mesh-loop" \
    --label "mesh-loop.dev/sample-app=${app}" \
    -t "${image}" \
    "${ROOT_DIR}/apps/${app}" >/dev/null
}

load_sample_app() {
  local app="$1"
  local cluster="$2"
  local image="mesh-loop/${app}:${SAMPLE_APP_VERSION}"

  if ! kind_cluster_exists "${cluster}"; then
    die "Kind cluster ${cluster} does not exist; run infra/bootstrap/00-kind.sh first"
  fi

  log "Loading ${image} into kind-${cluster}"
  kind load docker-image "${image}" --name "${cluster}" >/dev/null
}

for app in checkout pricing inventory; do
  build_sample_app "${app}"
done

load_sample_app checkout east

for cluster in east west; do
  load_sample_app pricing "${cluster}"
  load_sample_app inventory "${cluster}"
done

log "Sample app images are built and loaded"
