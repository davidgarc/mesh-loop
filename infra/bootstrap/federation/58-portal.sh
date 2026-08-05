#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

FEDERATION_PORTAL_API_VERSION='0.2.0'
FEDERATION_PORTAL_WEB_VERSION='0.2.0'

for command_name in curl docker jq kind kubectl openssl yq; do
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
pf_log="$(mktemp "${TMPDIR:-/tmp}/mesh-loop-federation-portal-gitea.XXXXXX")"
pf_pid=''
cleanup() {
  [[ -z "${pf_pid}" ]] || kill "${pf_pid}" >/dev/null 2>&1 || true
  case "${trust_dir}" in
    "${TMPDIR:-/tmp}"/mesh-loop-federation-portal-trust.*) rm -rf -- "${trust_dir}" ;;
  esac
  rm -f -- "${pf_log}"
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

credentials_dir="$(federation_state_dir)/credentials"
portal_user='federation-portal'
portal_password_file="${credentials_dir}/portal-gitea-password"
portal_netrc_file="${credentials_dir}/portal-gitea.netrc"
mkdir -p "${credentials_dir}"
chmod 0700 "$(federation_state_dir)" "${credentials_dir}"
if [[ ! -s "${portal_password_file}" ]]; then
  openssl rand -hex 24 >"${portal_password_file}"
fi
chmod 0600 "${portal_password_file}"
portal_password="$(<"${portal_password_file}")"
printf 'machine 127.0.0.1 login %s password %s\n' "${portal_user}" "${portal_password}" \
  >"${portal_netrc_file}"
chmod 0600 "${portal_netrc_file}"

gitea_pod="$(kubectl --context kind-mgmt -n mesh-git get pod \
  -l app.kubernetes.io/name=federation-gitea -o jsonpath='{.items[0].metadata.name}')"
if ! kubectl --context kind-mgmt -n mesh-git exec "${gitea_pod}" -- \
  su git -c 'gitea admin user list --config /data/gitea/conf/app.ini' 2>/dev/null | \
  awk '{print $2}' | grep -Fxq "${portal_user}"; then
  federation_log 'Creating dedicated non-admin Gitea identity for the federation portal'
  kubectl --context kind-mgmt -n mesh-git exec "${gitea_pod}" -- \
    env PORTAL_GITEA_PASSWORD="${portal_password}" sh -c \
    'su git -c "gitea admin user create --username federation-portal --password ${PORTAL_GITEA_PASSWORD} --email federation-portal@example.local --must-change-password=false --config /data/gitea/conf/app.ini"' \
    >/dev/null
fi
unset portal_password

pf_pid="$(federation_gitops_start_port_forward "${pf_log}")"
federation_gitops_wait_for_gitea || federation_die 'target runtime Git did not become reachable'
gitea_api="http://127.0.0.1:${FEDERATION_GITEA_PORT}/api/v1"
curl --silent --fail --netrc-file "$(federation_gitops_netrc_file)" \
  -H 'Content-Type: application/json' -X PUT -d '{"permission":"write"}' \
  "${gitea_api}/repos/${FEDERATION_GITEA_OWNER}/${FEDERATION_GITEA_REPO}/collaborators/${portal_user}" \
  >/dev/null
permission="$(curl --silent --fail --netrc-file "$(federation_gitops_netrc_file)" \
  "${gitea_api}/repos/${FEDERATION_GITEA_OWNER}/${FEDERATION_GITEA_REPO}/collaborators/${portal_user}/permission" | \
  jq -r '.permission')"
[[ "${permission}" == 'write' ]] || federation_die "portal collaborator permission is ${permission:-absent}, not write"
is_admin="$(curl --silent --fail --netrc-file "${portal_netrc_file}" \
  "${gitea_api}/user" | jq -r '.is_admin')"
[[ "${is_admin}" == 'false' ]] || federation_die 'portal Gitea identity is unexpectedly administrative'

revoke_named_tokens() {
  local netrc_file="$1"
  local username="$2"
  local token_id
  while IFS= read -r token_id; do
    [[ -z "${token_id}" ]] || curl --silent --fail --netrc-file "${netrc_file}" \
      -X DELETE "${gitea_api}/users/${username}/tokens/${token_id}" >/dev/null
  done < <(curl --silent --fail --netrc-file "${netrc_file}" \
    "${gitea_api}/users/${username}/tokens" | \
    jq -r '.[] | select(.name | startswith("federation-portal-")) | .id')
}

# Revoke the original admin-account portal PAT as well as the dedicated user's
# prior PAT before minting one fresh runtime token.
revoke_named_tokens "$(federation_gitops_netrc_file)" "${FEDERATION_GITEA_USER}"
revoke_named_tokens "${portal_netrc_file}" "${portal_user}"
token_name="federation-portal-$(date -u +%Y%m%dT%H%M%SZ)"
token_response="$(curl --silent --fail --netrc-file "${portal_netrc_file}" \
  -H 'Content-Type: application/json' -X POST \
  -d "$(jq -nc --arg name "${token_name}" '{name:$name,scopes:["write:repository","read:repository"]}')" \
  "${gitea_api}/users/${portal_user}/tokens")"
token="$(jq -r '.sha1 // empty' <<<"${token_response}")"
[[ -n "${token}" ]] || federation_die 'Gitea did not return a dedicated portal token'
kubectl --context kind-mgmt -n portal create secret generic federation-portal-gitea-token \
  --from-literal=GITEA_TOKEN="${token}" --dry-run=client -o yaml | \
  kubectl --context kind-mgmt apply -f - >/dev/null
unset token token_response

for owner_slug in pki-security b02-pricing; do
  approval_file="${credentials_dir}/portal-${owner_slug}-approval-token"
  if [[ ! -s "${approval_file}" ]]; then
    openssl rand -hex 32 >"${approval_file}"
  fi
  chmod 0600 "${approval_file}"
done
pki_approval_token="$(<"${credentials_dir}/portal-pki-security-approval-token")"
b02_approval_token="$(<"${credentials_dir}/portal-b02-pricing-approval-token")"
pki_hash="$(printf '%s' "${pki_approval_token}" | openssl dgst -sha256 -r | awk '{print $1}')"
b02_hash="$(printf '%s' "${b02_approval_token}" | openssl dgst -sha256 -r | awk '{print $1}')"
approval_identities="$(jq -nc \
  --arg pkiHash "${pki_hash}" --arg b02Hash "${b02_hash}" \
  '[{tokenSha256:$pkiHash,subject:"pki-security-local",owners:["PKI/Security"]},{tokenSha256:$b02Hash,subject:"b02-pricing-owner-local",owners:["B02 Pricing Owner"]}]')"
kubectl --context kind-mgmt -n portal create secret generic federation-portal-approvers \
  --from-literal=FEDERATION_APPROVAL_IDENTITIES="${approval_identities}" \
  --dry-run=client -o yaml | kubectl --context kind-mgmt apply -f - >/dev/null
unset approval_identities pki_hash b02_hash pki_approval_token b02_approval_token

kubectl --context kind-mgmt apply \
  -f "${ROOT_DIR}/gitops/federation/platform/mgmt/portal.yaml" >/dev/null
kubectl --context kind-mgmt -n portal rollout restart deployment/federation-portal-api >/dev/null
kubectl --context kind-mgmt -n portal rollout restart deployment/federation-portal-web >/dev/null
kubectl --context kind-mgmt -n portal rollout status deployment/federation-portal-api \
  --timeout=300s >/dev/null
kubectl --context kind-mgmt -n portal rollout status deployment/federation-portal-web \
  --timeout=300s >/dev/null

federation_log 'P6 target portal is ready on mgmt; it remains off every application data path'
