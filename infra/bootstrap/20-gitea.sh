#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase2_cmds
ensure_docker_running

if ! kind_cluster_exists mgmt; then
  die "Kind cluster mgmt does not exist; run infra/bootstrap/00-kind.sh first"
fi

export_kind_kubeconfig mgmt
wait_for_cluster_ready mgmt

log "Applying Gitea ${GITEA_VERSION} manifests to kind-mgmt"
kubectl --context kind-mgmt apply -f "${ROOT_DIR}/infra/gitea/gitea.yaml"

kubectl --context kind-mgmt -n "${GITEA_NAMESPACE}" wait \
  --for=condition=Available \
  deployment/gitea \
  --timeout=300s

pod="$(
  kubectl --context kind-mgmt -n "${GITEA_NAMESPACE}" get pod \
    -l app.kubernetes.io/name=gitea \
    -o jsonpath='{.items[0].metadata.name}'
)"

log "Ensuring Gitea admin user ${GITEA_ADMIN_USER}"
if kubectl --context kind-mgmt -n "${GITEA_NAMESPACE}" exec "${pod}" -- \
  su git -c "gitea admin user list --config /data/gitea/conf/app.ini" \
  | awk '{print $2}' \
  | grep -Fxq "${GITEA_ADMIN_USER}"; then
  log "Gitea admin user ${GITEA_ADMIN_USER} already exists"
else
  kubectl --context kind-mgmt -n "${GITEA_NAMESPACE}" exec "${pod}" -- \
    su git -c "gitea admin user create \
      --admin \
      --username "${GITEA_ADMIN_USER}" \
      --password "${GITEA_ADMIN_PASSWORD}" \
      --email "${GITEA_ADMIN_EMAIL}" \
      --must-change-password=false \
      --config /data/gitea/conf/app.ini"
fi

pf_log="$(mktemp -t mesh-loop-gitea-port-forward.XXXXXX.log)"
pf_pid="$(start_gitea_port_forward "${pf_log}")"
trap 'kill "${pf_pid}" >/dev/null 2>&1 || true; rm -f "${pf_log}"' EXIT

wait_for_gitea_http

if gitea_api GET "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}" >/dev/null 2>&1; then
  log "Gitea repo ${GITEA_OWNER}/${GITEA_REPO} already exists"
else
  log "Creating Gitea repo ${GITEA_OWNER}/${GITEA_REPO}"
  gitea_api POST "/api/v1/user/repos" \
    "{\"name\":\"${GITEA_REPO}\",\"private\":false,\"auto_init\":false,\"default_branch\":\"main\"}" >/dev/null
fi

log "Gitea is ready at in-cluster URL http://gitea.local/${GITEA_OWNER}/${GITEA_REPO}"
