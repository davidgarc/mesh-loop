#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=authz/common.sh
source "${ROOT_DIR}/demos/authz/common.sh"

gitea_pf_pid=""
token_pf_pid=""
gateway_pf_pid=""
gitea_pf_log=""
token_pf_log=""
gateway_pf_log=""

cleanup() {
  if [[ -n "${gitea_pf_pid}" ]]; then
    kill "${gitea_pf_pid}" >/dev/null 2>&1 || true
    wait "${gitea_pf_pid}" 2>/dev/null || true
  fi
  if [[ -n "${token_pf_pid}" ]]; then
    kill "${token_pf_pid}" >/dev/null 2>&1 || true
    wait "${token_pf_pid}" 2>/dev/null || true
  fi
  if [[ -n "${gateway_pf_pid}" ]]; then
    kill "${gateway_pf_pid}" >/dev/null 2>&1 || true
    wait "${gateway_pf_pid}" 2>/dev/null || true
  fi
  rm -f "${gitea_pf_log:-}" "${token_pf_log:-}" "${gateway_pf_log:-}"
}
trap cleanup EXIT

cd "${ROOT_DIR}"

if [[ "${MESH_LOOP_SKIP_UP:-0}" != "1" ]]; then
  make up
fi

for app in app-east-authz-system app-east-checkout app-east-pricing; do
  wait_for_app "${app}"
done

gitea_pf_log="$(mktemp -t mesh-loop-phase15-gitea.XXXXXX.log)"
gitea_pf_pid="$(start_gitea_port_forward "${gitea_pf_log}")"
wait_for_gitea_http
pass "Gitea is reachable through port-forward"

clean_portal_pricing_grants
commit_manifest "mesh-policies/east/github-actions-authz/phase15-github-actions.yaml" \
  "${ROOT_DIR}/demos/authz/phase15-github-actions.yaml" \
  "phase-15: enable GitHub Actions OIDC policy"
refresh_policy_appset

wait_for_app mesh-policy-east-github-actions-authz
wait_for_app mesh-policy-east-pricing
wait_for_request_authn east checkout github-actions-oidc
wait_for_request_authn east pricing pricing-github-actions-oidc
wait_for_policy east checkout github-actions-pricing-scope
wait_for_policy east pricing allow-authz-gateway-to-pricing
wait_for_policy east pricing pricing-github-actions-scope

token_pf_log="$(mktemp -t mesh-loop-phase15-token.XXXXXX.log)"
token_pf_pid="$(start_token_issuer_port_forward "${token_pf_log}")"
wait_for_token_issuer
print_token_claims github-actions valid

gateway_pf_log="$(mktemp -t mesh-loop-phase15-gateway.XXXXXX.log)"
gateway_pf_pid="$(start_authz_gateway_port_forward "${gateway_pf_log}")"
wait_for_authz_gateway

url="http://127.0.0.1:${AUTHZ_GATEWAY_PORT}/price?sku=SKU-CI-DEMO"
body_file="$(mktemp -t mesh-loop-phase15-body.XXXXXX.json)"

status="$(curl_status "${url}" "" "${body_file}")"
[[ "${status}" != "200" ]] || fail "missing CI token unexpectedly reached pricing"
pass "missing CI token is denied at ingress (${status})"

for fixture in \
  expired \
  wrong-audience \
  wrong-repository-owner \
  wrong-repository \
  wrong-ref \
  wrong-environment \
  missing-machine-scope; do
  ci_token="$(token github-actions "${fixture}")"
  status="$(curl_status "${url}" "${ci_token}" "${body_file}")"
  [[ "${status}" != "200" ]] || fail "${fixture} token unexpectedly reached pricing"
  pass "${fixture} CI token is denied (${status})"
done

valid_token="$(token github-actions valid)"
status="$(curl_status "${url}" "${valid_token}" "${body_file}")"
[[ "${status}" == "200" ]] || fail "valid GitHub Actions-like token was denied: ${status}"
grep -q '"app":"pricing"' "${body_file}" ||
  fail "valid GitHub Actions-like token did not reach pricing"
pass "valid GitHub Actions-like OIDC token reaches pricing"

ensure_curl_pod
kubectl --context kind-east -n traffic-gen exec mesh-loop-authz-curl -- \
  curl -sS -o /tmp/direct-pricing-ci-body.json -w '%{http_code}' \
  -H "Authorization: Bearer ${valid_token}" \
  --max-time 10 \
  "http://pricing.pricing.svc.cluster.local:8080/price?sku=SKU-CI-DEMO" \
  >/tmp/mesh-loop-direct-pricing-ci-status.txt
direct_status="$(cat /tmp/mesh-loop-direct-pricing-ci-status.txt)"
[[ "${direct_status}" != "200" ]] || fail "in-mesh workload bypassed the gateway-only CI policy"
pass "valid CI token from unapproved in-mesh workload is denied (${direct_status})"

pass "phase15 machine-to-machine and job-token demo"
