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

image="mesh-loop/portal-api:${PORTAL_API_VERSION}"

log "Building portal API image ${image}"
docker build \
  --label "org.opencontainers.image.source=mesh-loop" \
  --label "mesh-loop.dev/component=portal-api" \
  -t "${image}" \
  "${ROOT_DIR}/portal/api" >/dev/null

log "Loading ${image} into kind-mgmt"
kind load docker-image "${image}" --name mgmt >/dev/null

log "Ensuring portal namespace"
kubectl --context kind-mgmt create namespace portal --dry-run=client -o yaml \
  | kubectl --context kind-mgmt apply -f - >/dev/null
kubectl --context kind-mgmt label namespace portal \
  app.kubernetes.io/part-of=mesh-loop \
  --overwrite >/dev/null

if kubectl --context kind-mgmt -n portal get secret portal-gitea-token \
  -o jsonpath='{.data.GITEA_TOKEN}' 2>/dev/null | grep -q .; then
  log "Portal Gitea token Secret already exists"
else
  pod="$(
    kubectl --context kind-mgmt -n "${GITEA_NAMESPACE}" get pod \
      -l app.kubernetes.io/name=gitea \
      -o jsonpath='{.items[0].metadata.name}'
  )"

  token_name="mesh-loop-portal-$(date +%Y%m%d%H%M%S)"
  log "Generating Gitea access token ${token_name} for portal API"
  token="$(
    kubectl --context kind-mgmt -n "${GITEA_NAMESPACE}" exec "${pod}" -- \
      su git -c "gitea admin user generate-access-token \
        --username ${GITEA_ADMIN_USER} \
        --token-name ${token_name} \
        --scopes write:repository,read:repository \
        --raw \
        --config /data/gitea/conf/app.ini"
  )"

  if [[ -z "${token}" ]]; then
    die "Gitea did not return a portal token"
  fi

  kubectl --context kind-mgmt -n portal create secret generic portal-gitea-token \
    --from-literal=GITEA_TOKEN="${token}" \
    --dry-run=client \
    -o yaml \
    | kubectl --context kind-mgmt apply -f - >/dev/null
fi

kubectl --context kind-mgmt -n portal delete pod \
  -l app.kubernetes.io/name=portal-api \
  --ignore-not-found=true \
  --wait=false >/dev/null

log "Portal API image and Gitea token Secret are ready"
