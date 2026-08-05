#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=../../infra/bootstrap/federation/gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

fail() {
  printf 'FAIL P6 guided portal: %s\n' "$*" >&2
  exit 1
}

for command_name in base64 curl jq kubectl openssl rg; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running
istioctl="$(federation_istioctl)"
[[ -x "${istioctl}" ]] || fail 'pinned istioctl is absent'
kubectl --context kind-mgmt -n portal rollout status deployment/federation-portal-api \
  --timeout=120s >/dev/null || fail 'target portal API is not ready'

portal_port="${FEDERATION_PORTAL_TEST_PORT:-28080}"
pf_log="$(mktemp "${TMPDIR:-/tmp}/mesh-loop-federation-portal-api.log.XXXXXX")"
kubectl --context kind-mgmt -n portal port-forward service/portal-api \
  "${portal_port}:80" >"${pf_log}" 2>&1 &
pf_pid="$!"
cleanup() {
  kill "${pf_pid}" >/dev/null 2>&1 || true
  unset pki_approval_token b02_approval_token
  rm -f -- "${pf_log}"
}
trap cleanup EXIT
for _ in $(seq 1 60); do
  curl --silent --fail "http://127.0.0.1:${portal_port}/healthz" >/dev/null 2>&1 && break
  sleep 1
done
curl --silent --fail "http://127.0.0.1:${portal_port}/healthz" >/dev/null || {
  cat "${pf_log}" >&2 || true
  fail 'portal API did not become reachable'
}

credentials_dir="$(federation_state_dir)/credentials"
pki_approval_file="${credentials_dir}/portal-pki-security-approval-token"
b02_approval_file="${credentials_dir}/portal-b02-pricing-approval-token"
[[ -s "${pki_approval_file}" && -s "${b02_approval_file}" ]] || \
  fail 'runtime-only portal approver credentials are absent'
pki_approval_token="$(<"${pki_approval_file}")"
b02_approval_token="$(<"${b02_approval_file}")"

api_get() {
  curl --silent --show-error --fail "http://127.0.0.1:${portal_port}/federation/state"
}

action_revision=''
api_action() {
  local action="$1"
  local resource_id="$2"
  local expected_revision="$3"
  local token="$4"
  local expected_owner="$5"
  local expected_subject="$6"
  local reason="$7"
  local payload
  local response
  payload="$(jq -n \
    --arg resourceId "${resource_id}" \
    --arg expectedRevision "${expected_revision}" \
    --arg reason "${reason}" \
    '{resourceId:$resourceId,expectedRevision:$expectedRevision,reason:$reason}')"
  response="$(curl --silent --show-error --fail-with-body \
    -H "Authorization: Bearer ${token}" \
    -H 'Content-Type: application/json' \
    --data "${payload}" \
    "http://127.0.0.1:${portal_port}/federation/actions/${action}")" || \
    fail "portal action ${action}/${resource_id} failed: ${response}"
  action_revision="$(jq -r '.desired.revision' <<<"${response}")"
  [[ "${action_revision}" =~ ^[0-9a-f]{40}$ ]] || fail "portal action ${action} returned an invalid revision"
  [[ "$(jq -r '.approval.owner' <<<"${response}")" == "${expected_owner}" ]] || \
    fail "portal action ${action} did not derive owner from the authenticated actor"
  [[ "$(jq -r '.approval.approvedBy' <<<"${response}")" == "${expected_subject}" ]] || \
    fail "portal action ${action} did not derive approvedBy from the authenticated actor"
}

wait_reconciled() {
  local revision="$1"
  federation_gitops_wait_revision "${revision}" || fail "Argo did not reconcile all four Applications to ${revision}"
}

proxy_root_count() {
  local cluster="$1"
  local proxy="$2"
  "${istioctl}" --context "kind-${cluster}" proxy-config secret "${proxy}" -o json 2>/dev/null | \
    jq -r '.dynamicActiveSecrets[]? | select(.name == "ROOTCA") | .secret.validationContext.trustedCa.inlineBytes' | \
    base64 --decode 2>/dev/null | rg -c -- '-----BEGIN CERTIFICATE-----'
}

wait_root_convergence() {
  local expected="$1"
  local converged
  local cluster
  local pod
  for _ in $(seq 1 120); do
    converged='true'
    for cluster in b01-a b01-b; do
      pod="$(kubectl --context "kind-${cluster}" -n checkout get pod -l app=checkout-client -o jsonpath='{.items[0].metadata.name}')"
      [[ "$(proxy_root_count "${cluster}" "${pod}.checkout")" == "${expected}" ]] || converged='false'
    done
    for cluster in b02-a b02-b; do
      pod="$(kubectl --context "kind-${cluster}" -n pricing get pod -l app=pricing -o jsonpath='{.items[0].metadata.name}')"
      [[ "$(proxy_root_count "${cluster}" "${pod}.pricing")" == "${expected}" ]] || converged='false'
    done
    [[ "${converged}" == 'true' ]] && return 0
    sleep 1
  done
  fail "active workload proxies did not converge to ${expected} public root(s)"
}

wait_grant_convergence() {
  local expected="$1"
  local converged
  local cluster
  local listener
  local policy
  local pricing
  local principal='spiffe://b01.mesh.local/ns/checkout/sa/checkout'
  for _ in $(seq 1 120); do
    converged='true'
    for cluster in b02-a b02-b; do
      pricing="$(kubectl --context "kind-${cluster}" -n pricing get pod -l app=pricing -o jsonpath='{.items[0].metadata.name}')"
      listener="$("${istioctl}" --context "kind-${cluster}" proxy-config listener "${pricing}.pricing" --port 15006 -o json 2>/dev/null || true)"
      policy="$(kubectl --context "kind-${cluster}" -n pricing get authorizationpolicy pricing-allow-exact-b01-checkout -o json 2>/dev/null || true)"
      if [[ "${expected}" == 'grant' ]]; then
        [[ -n "${policy}" && "${listener}" == *"${principal}"* ]] || converged='false'
      else
        [[ -z "${policy}" && -n "${listener}" && "${listener}" != *"${principal}"* ]] || converged='false'
      fi
    done
    [[ "${converged}" == 'true' ]] && return 0
    sleep 2
  done
  fail "B02 grant state did not converge to ${expected}"
}

restart_b01_callers() {
  local canonical
  local cluster
  local sibling
  local wrong
  for cluster in b01-a b01-b; do
    context="kind-${cluster}"
    canonical="$(kubectl --context "${context}" -n checkout get pod -l app=checkout-client -o jsonpath='{.items[*].metadata.name}')"
    sibling="$(kubectl --context "${context}" -n checkout get pod -l app=checkout-sibling-client -o jsonpath='{.items[*].metadata.name}')"
    wrong="$(kubectl --context "${context}" -n checkout-wrong get pod -l app=checkout-wrong-client -o jsonpath='{.items[*].metadata.name}')"
    kubectl --context "${context}" -n checkout rollout restart deployment/checkout-client >/dev/null
    kubectl --context "${context}" -n checkout rollout restart deployment/checkout-sibling-client >/dev/null
    kubectl --context "${context}" -n checkout-wrong rollout restart deployment/checkout-wrong-client >/dev/null
    kubectl --context "${context}" -n checkout rollout status deployment/checkout-client --timeout=240s >/dev/null
    kubectl --context "${context}" -n checkout rollout status deployment/checkout-sibling-client --timeout=240s >/dev/null
    kubectl --context "${context}" -n checkout-wrong rollout status deployment/checkout-wrong-client --timeout=240s >/dev/null
    for pod in ${canonical}; do
      kubectl --context "${context}" -n checkout wait --for=delete "pod/${pod}" --timeout=120s >/dev/null
    done
    for pod in ${sibling}; do
      kubectl --context "${context}" -n checkout wait --for=delete "pod/${pod}" --timeout=120s >/dev/null
    done
    for pod in ${wrong}; do
      kubectl --context "${context}" -n checkout-wrong wait --for=delete "pod/${pod}" --timeout=120s >/dev/null
    done
  done
}

evidence_dir="$(federation_state_dir)/evidence"
probes_file="${evidence_dir}/p6-guided-probes.json"
mkdir -p "${evidence_dir}"
chmod 0700 "${evidence_dir}"
printf '[]\n' >"${probes_file}"
chmod 0600 "${probes_file}"

append_probe() {
  local id="$1"
  local revision="$2"
  local result="$3"
  local status="$4"
  local principal="$5"
  local source="$6"
  local destination="$7"
  local marker="$8"
  local detail="$9"
  local evidence_id="p6-${id}-${revision:0:12}"
  local tmp="${probes_file}.tmp"
  jq \
    --arg id "${id}" --arg revision "${revision}" --arg evidenceRevision "${evidence_id}" \
    --arg result "${result}" --arg principal "${principal}" --arg source "${source}" \
    --arg destination "${destination}" --arg marker "${marker}" --arg detail "${detail}" \
    --argjson status "${status}" \
    '. + [{id:$id,desiredRevision:$revision,evidenceRevision:$evidenceRevision,result:$result,httpStatus:$status,observedPrincipal:(if $principal == "" then null else $principal end),sourceCluster:$source,destinationCluster:$destination,destinationMarker:(if $marker == "" then null else $marker end),failureDetail:(if $detail == "" then null else $detail end)}]' \
    "${probes_file}" >"${tmp}"
  mv "${tmp}" "${probes_file}"
}

append_matrix() {
  local prefix="$1"
  local revision="$2"
  local result="$3"
  local status="$4"
  local principal="$5"
  local detail="$6"
  for source in b01-a b01-b; do
    for destination in b02-a b02-b; do
      marker=''
      [[ "${status}" == '200' ]] && marker="${destination}"
      append_probe "${prefix}-${source}-${destination}" "${revision}" "${result}" \
        "${status}" "${principal}" "${source}" "${destination}" "${marker}" "${detail}"
    done
  done
}

fingerprint() {
  openssl x509 -in "$1" -noout -fingerprint -sha256 | \
    sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]'
}
b01_fp="$(fingerprint "$(federation_state_dir)/pki/b01/root-cert.pem")"
b02_fp="$(fingerprint "$(federation_state_dir)/pki/b02/root-cert.pem")"

publish_evidence() {
  local stage="$1"
  local revision="$2"
  local bound="$3"
  local grant="$4"
  local observed_principal="$5"
  local observed_at
  local evidence_revision
  local evidence_file="${evidence_dir}/p6-effective-state.json"
  observed_at="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
  evidence_revision="p6-${stage}-${revision:0:12}"
  if [[ "${bound}" == 'true' ]]; then
    roots="$(jq -n --arg b01 "${b01_fp}" --arg b02 "${b02_fp}" '[{domainId:"b01",rootFingerprints:[$b01,$b02]},{domainId:"b02",rootFingerprints:[$b01,$b02]}]')"
  else
    roots="$(jq -n --arg b01 "${b01_fp}" --arg b02 "${b02_fp}" '[{domainId:"b01",rootFingerprints:[$b01]},{domainId:"b02",rootFingerprints:[$b02]}]')"
  fi
  jq -n \
    --arg schemaVersion 'mesh-loop.federation.evidence/v1' \
    --arg evidenceRevision "${evidence_revision}" \
    --arg desiredRevision "${revision}" \
    --arg observedAt "${observed_at}" \
    --arg principal "${observed_principal}" \
    --argjson roots "${roots}" \
    --argjson bound "${bound}" \
    --argjson grant "${grant}" \
    --slurpfile probes "${probes_file}" \
    '{schemaVersion:$schemaVersion,evidenceRevision:$evidenceRevision,desiredRevision:$desiredRevision,observedAt:$observedAt,domains:$roots,trustRelationships:[{id:"b01-trusts-b02",bound:$bound,validatorRootFingerprints:($roots[]|select(.domainId=="b01")|.rootFingerprints)},{id:"b02-trusts-b01",bound:$bound,validatorRootFingerprints:($roots[]|select(.domainId=="b02")|.rootFingerprints)}],grants:[{id:"b01-checkout-to-b02-pricing",enforced:$grant,observedPrincipal:(if $principal == "" then null else $principal end)}],probes:$probes[0]}' \
    >"${evidence_file}"
  chmod 0600 "${evidence_file}"
  kubectl --context kind-mgmt -n portal create configmap federation-effective-evidence \
    --from-file="evidence.json=${evidence_file}" --dry-run=client -o yaml | \
    kubectl --context kind-mgmt apply -f - >/dev/null
  state="$(api_get)" || fail "portal state failed after ${stage} evidence publication"
  [[ "$(jq -r '.desired.revision' <<<"${state}")" == "${revision}" ]] || fail "portal desired revision drifted after ${stage}"
  [[ "$(jq -r '.reconciliation.reconciled' <<<"${state}")" == 'true' ]] || fail "portal did not report separately reconciled after ${stage}"
  [[ "$(jq -r '.effective.current' <<<"${state}")" == 'true' ]] || fail "portal did not accept current revision-bound evidence after ${stage}"
}

state="$(api_get)" || fail 'portal federation state is unavailable'
revision="$(jq -r '.desired.revision' <<<"${state}")"
[[ "${revision}" =~ ^[0-9a-f]{40}$ ]] || fail 'portal did not expose current runtime Git revision'
unauth_payload="$(jq -n --arg resourceId 'b01-checkout-to-b02-pricing' \
  --arg expectedRevision "${revision}" \
  '{resourceId:$resourceId,expectedRevision:$expectedRevision,reason:"missing authentication negative proof"}')"
unauth_status="$(curl --silent --output /dev/null --write-out '%{http_code}' \
  -H 'Content-Type: application/json' --data "${unauth_payload}" \
  "http://127.0.0.1:${portal_port}/federation/actions/grant")"
[[ "${unauth_status}" == '401' ]] || fail "unauthenticated mutation returned ${unauth_status}, expected 401"
[[ "$(jq -r '.desired.revision' <<<"$(api_get)")" == "${revision}" ]] || \
  fail 'unauthenticated mutation changed desired Git revision'
grant_state="$(jq -r '.grants[] | select(.id == "b01-checkout-to-b02-pricing") | .desiredPresent' <<<"${state}")"
[[ "${grant_state}" != 'null' && -n "${grant_state}" ]] || fail 'portal reported a drifted initial grant state'
if [[ "${grant_state}" == 'true' ]]; then
  api_action revoke b01-checkout-to-b02-pricing "${revision}" \
    "${b02_approval_token}" 'B02 Pricing Owner' 'b02-pricing-owner-local' \
    'P6 recovery from interrupted temporary grant'
  revision="${action_revision}"
  wait_reconciled "${revision}"
  wait_grant_convergence revoked
  restart_b01_callers
fi

# PKI/Security removes each directional public-root binding. Each action is an
# atomic, topology-locked Git commit; no workload resource is directly applied.
api_action trust-remove b01-trusts-b02 "${revision}" \
  "${pki_approval_token}" 'PKI/Security' 'pki-security-local' \
  'P6 guided local-root failure proof'
revision="${action_revision}"
api_action trust-remove b02-trusts-b01 "${revision}" \
  "${pki_approval_token}" 'PKI/Security' 'pki-security-local' \
  'P6 guided local-root failure proof'
revision="${action_revision}"
wait_reconciled "${revision}"
wait_root_convergence 1
restart_b01_callers
"${ROOT_DIR}/tests/federation/p6-trustless.sh"
append_matrix trustless "${revision}" FAILED 503 '' 'CERTIFICATE_VERIFY_FAILED; B02 app unchanged'
publish_evidence trustless "${revision}" false false ''

# Restore trust and retain B02 default-deny with no exact grant.
api_action trust-bind b01-trusts-b02 "${revision}" \
  "${pki_approval_token}" 'PKI/Security' 'pki-security-local' \
  'P6 guided bound public-root proof'
revision="${action_revision}"
api_action trust-bind b02-trusts-b01 "${revision}" \
  "${pki_approval_token}" 'PKI/Security' 'pki-security-local' \
  'P6 guided bound public-root proof'
revision="${action_revision}"
wait_reconciled "${revision}"
wait_root_convergence 2
restart_b01_callers
P5_EXPECTATION=revoked "${ROOT_DIR}/tests/federation/exact-authorization.sh"
principal='spiffe://b01.mesh.local/ns/checkout/sa/checkout'
append_matrix trust-only "${revision}" DENIED 403 "${principal}" 'B02 RBAC default-deny; app unchanged'
publish_evidence trust-only "${revision}" true false "${principal}"

# Prove that the authenticated PKI actor cannot exercise B02-owned authorization.
bad_payload="$(jq -n --arg resourceId 'b01-checkout-to-b02-pricing' --arg expectedRevision "${revision}" \
  '{resourceId:$resourceId,expectedRevision:$expectedRevision,reason:"negative authenticated-owner-boundary proof"}')"
bad_status="$(curl --silent --output /dev/null --write-out '%{http_code}' \
  -H "Authorization: Bearer ${pki_approval_token}" \
  -H 'Content-Type: application/json' --data "${bad_payload}" \
  "http://127.0.0.1:${portal_port}/federation/actions/grant")"
[[ "${bad_status}" == '403' ]] || fail "wrong authenticated owner grant returned ${bad_status}, expected 403"
[[ "$(jq -r '.desired.revision' <<<"$(api_get)")" == "${revision}" ]] || fail 'wrong authenticated owner changed desired Git revision'

api_action grant b01-checkout-to-b02-pricing "${revision}" \
  "${b02_approval_token}" 'B02 Pricing Owner' 'b02-pricing-owner-local' \
  'P6 exact B01 checkout access proof'
revision="${action_revision}"
wait_reconciled "${revision}"
wait_grant_convergence grant
restart_b01_callers
P5_EXPECTATION=grant "${ROOT_DIR}/tests/federation/exact-authorization.sh"
append_matrix exact-grant "${revision}" ALLOWED 200 "${principal}" ''
sibling='spiffe://b01.mesh.local/ns/checkout/sa/checkout-sibling'
append_matrix sibling-denied "${revision}" DENIED 403 "${sibling}" 'B02 RBAC denied sibling identity'
publish_evidence exact-grant "${revision}" true true "${principal}"

api_action revoke b01-checkout-to-b02-pricing "${revision}" \
  "${b02_approval_token}" 'B02 Pricing Owner' 'b02-pricing-owner-local' \
  'P6 exact grant revocation proof'
revision="${action_revision}"
wait_reconciled "${revision}"
wait_grant_convergence revoked
restart_b01_callers
P5_EXPECTATION=revoked "${ROOT_DIR}/tests/federation/exact-authorization.sh"
append_matrix revoked "${revision}" DENIED 403 "${principal}" 'principal absent from B02 listeners; B02 RBAC denied'
publish_evidence revoked "${revision}" true false "${principal}"

printf 'PASS P6 guided portal: portal Git actions + four-app reconciliation + revision-bound live evidence showed 503 -> 403 -> 200 -> sibling 403 -> revoke 403; final state is secure revoked\n'
