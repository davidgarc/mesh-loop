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

restart_deployment_if_present() {
  local cluster="$1"
  local namespace="$2"
  local deployment="$3"

  if kubectl --context "kind-${cluster}" -n "${namespace}" get deployment "${deployment}" >/dev/null 2>&1; then
    log "Restarting ${namespace}/${deployment} in kind-${cluster} to pick up reloaded local image"
    kubectl --context "kind-${cluster}" -n "${namespace}" rollout restart "deployment/${deployment}" >/dev/null
  fi
}

for app in checkout pricing inventory token-issuer; do
  build_sample_app "${app}"
done

for cluster in east west; do
  for app in checkout pricing inventory token-issuer; do
    load_sample_app "${app}" "${cluster}"
  done
done

restart_deployment_if_present east checkout checkout
restart_deployment_if_present east pricing pricing
restart_deployment_if_present east inventory inventory
restart_deployment_if_present east authz-system mesh-token-issuer
restart_deployment_if_present west pricing pricing
restart_deployment_if_present west inventory inventory
restart_deployment_if_present west authz-system mesh-token-issuer

log "Sample app images are built and loaded"
