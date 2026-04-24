#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase1_cmds
ensure_docker_running

if ! kind_cluster_exists mgmt; then
  die "Kind cluster mgmt does not exist; run infra/bootstrap/00-kind.sh first"
fi

export_kind_kubeconfig mgmt

image="mesh-loop/portal-web:${PORTAL_WEB_VERSION}"

log "Building portal web image ${image}"
docker build \
  --label "org.opencontainers.image.source=mesh-loop" \
  --label "mesh-loop.dev/component=portal-web" \
  -t "${image}" \
  "${ROOT_DIR}/portal/web" >/dev/null

log "Loading ${image} into kind-mgmt"
kind load docker-image "${image}" --name mgmt >/dev/null

kubectl --context kind-mgmt -n portal delete pod \
  -l app.kubernetes.io/name=portal-web \
  --ignore-not-found=true \
  --wait=false >/dev/null

log "Portal web image is ready"
