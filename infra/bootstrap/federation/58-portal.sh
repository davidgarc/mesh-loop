#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

FEDERATION_PORTAL_API_VERSION='0.2.0'
FEDERATION_PORTAL_WEB_VERSION='0.2.0'

for command_name in docker kind kubectl yq; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running

for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  federation_wait_for_target_conformance "${cluster}" 30 || \
    federation_die "${cluster} is not an exact conforming federation target"
done
kubectl --context kind-mgmt -n mesh-git rollout status \
  deployment/federation-gitea --timeout=300s >/dev/null || \
  federation_die 'target runtime Git is not ready; run federation-management-gitops first'
kubectl --context kind-mgmt -n argocd get application federation-b01-a >/dev/null 2>&1 || \
  federation_die 'target Argo applications are absent; run federation-management-gitops first'

api_image="mesh-loop/federation-portal-api:${FEDERATION_PORTAL_API_VERSION}"
web_image="mesh-loop/federation-portal-web:${FEDERATION_PORTAL_WEB_VERSION}"
federation_log "Building target portal images ${api_image} and ${web_image}"
docker build \
  --label 'org.opencontainers.image.source=mesh-loop' \
  --label 'mesh-loop.dev/profile=federation' \
  --label 'mesh-loop.dev/component=portal-api' \
  --tag "${api_image}" "${ROOT_DIR}/portal/federation-api" >/dev/null
docker build \
  --label 'org.opencontainers.image.source=mesh-loop' \
  --label 'mesh-loop.dev/profile=federation' \
  --label 'mesh-loop.dev/component=portal-web' \
  --tag "${web_image}" "${ROOT_DIR}/portal/federation-web" >/dev/null
kind load docker-image "${api_image}" --name mgmt >/dev/null
kind load docker-image "${web_image}" --name mgmt >/dev/null

kubectl --context kind-mgmt create namespace portal --dry-run=client -o yaml | \
  kubectl --context kind-mgmt apply -f - >/dev/null
kubectl --context kind-mgmt label namespace portal \
  mesh-loop.dev/profile=federation mesh-loop.dev/role=management --overwrite >/dev/null

trust_dir="$(mktemp -d "${TMPDIR:-/tmp}/mesh-loop-federation-portal-trust.XXXXXX")"
cleanup() {
  case "${trust_dir}" in
    "${TMPDIR:-/tmp}"/mesh-loop-federation-portal-trust.*) rm -rf -- "${trust_dir}" ;;
  esac
}
trap cleanup EXIT
runtime_worktree="$(federation_state_dir)/runtime-git/worktree"
for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  source_file="${runtime_worktree}/clusters/${cluster}/10-p4-mesh-config.yaml"
  [[ -s "${source_file}" ]] || federation_die "${cluster} runtime trust manifest is absent"
  if [[ "${cluster}" == b01-* ]]; then
    relationship='b01-trusts-b02'
  else
    relationship='b02-trusts-b01'
  fi
  key_prefix="${relationship}--${cluster}"
  cp "${source_file}" "${trust_dir}/${key_prefix}--bound.yaml"
  cp "${source_file}" "${trust_dir}/${key_prefix}--unbound.yaml"
  yq eval -i '.data.mesh = ((.data.mesh | from_yaml | del(.caCertificates)) | to_yaml)' \
    "${trust_dir}/${key_prefix}--unbound.yaml"
done
kubectl --context kind-mgmt -n portal create configmap federation-portal-trust-manifests \
  --from-file="${trust_dir}" --dry-run=client -o yaml | \
  kubectl --context kind-mgmt apply -f - >/dev/null

if ! kubectl --context kind-mgmt -n portal get secret federation-portal-gitea-token \
  -o jsonpath='{.data.GITEA_TOKEN}' 2>/dev/null | grep -q .; then
  gitea_pod="$(kubectl --context kind-mgmt -n mesh-git get pod \
    -l app.kubernetes.io/name=federation-gitea -o jsonpath='{.items[0].metadata.name}')"
  token_name="federation-portal-$(date -u +%Y%m%dT%H%M%SZ)"
  federation_log 'Creating a repository-scoped runtime token for the target portal'
  token="$(kubectl --context kind-mgmt -n mesh-git exec "${gitea_pod}" -- \
    su git -c "gitea admin user generate-access-token \
      --username mesh --token-name ${token_name} \
      --scopes write:repository,read:repository --raw \
      --config /data/gitea/conf/app.ini")"
  [[ -n "${token}" ]] || federation_die 'Gitea did not return a portal token'
  kubectl --context kind-mgmt -n portal create secret generic federation-portal-gitea-token \
    --from-literal=GITEA_TOKEN="${token}" --dry-run=client -o yaml | \
    kubectl --context kind-mgmt apply -f - >/dev/null
  unset token
fi

kubectl --context kind-mgmt apply \
  -f "${ROOT_DIR}/gitops/federation/platform/mgmt/portal.yaml" >/dev/null
kubectl --context kind-mgmt -n portal rollout restart deployment/federation-portal-api >/dev/null
kubectl --context kind-mgmt -n portal rollout restart deployment/federation-portal-web >/dev/null
kubectl --context kind-mgmt -n portal rollout status deployment/federation-portal-api \
  --timeout=300s >/dev/null
kubectl --context kind-mgmt -n portal rollout status deployment/federation-portal-web \
  --timeout=300s >/dev/null

federation_log 'P6 target portal is ready on mgmt; it remains off every application data path'
