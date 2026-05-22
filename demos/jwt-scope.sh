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

for app in app-east-authz-system app-west-authz-system app-east-checkout app-east-inventory app-east-pricing; do
  wait_for_app "${app}"
done

gitea_pf_log="$(mktemp -t mesh-loop-phase14-gitea.XXXXXX.log)"
gitea_pf_pid="$(start_gitea_port_forward "${gitea_pf_log}")"
wait_for_gitea_http
pass "Gitea is reachable through port-forward"

clean_portal_pricing_grants
commit_manifest "mesh-policies/east/checkout-authz/phase14-ingress.yaml" \
  "${ROOT_DIR}/demos/authz/phase14-ingress.yaml" \
  "phase-14: enable ingress user JWT policy"
commit_manifest "mesh-policies/east/pricing/phase14-user-jwt.yaml" \
  "${ROOT_DIR}/demos/authz/phase14-pricing.yaml" \
  "phase-14: enable pricing user JWT policy"
commit_manifest "mesh-policies/east/inventory/phase14-user-jwt.yaml" \
  "${ROOT_DIR}/demos/authz/phase14-inventory.yaml" \
  "phase-14: enable inventory user JWT policy"
commit_manifest "mesh-policies/west/pricing/phase14-user-jwt.yaml" \
  "${ROOT_DIR}/demos/authz/phase14-pricing.yaml" \
  "phase-14: enable west pricing user JWT policy"
commit_manifest "mesh-policies/west/inventory/phase14-user-jwt.yaml" \
  "${ROOT_DIR}/demos/authz/phase14-inventory.yaml" \
  "phase-14: enable west inventory user JWT policy"
refresh_policy_appset

wait_for_app mesh-policy-east-checkout-authz
wait_for_app mesh-policy-east-pricing
wait_for_app mesh-policy-east-inventory
wait_for_app mesh-policy-west-pricing
wait_for_app mesh-policy-west-inventory
wait_for_request_authn east checkout checkout-user-jwt
wait_for_request_authn east pricing pricing-user-jwt
wait_for_request_authn east inventory inventory-user-jwt
wait_for_request_authn west pricing pricing-user-jwt
wait_for_request_authn west inventory inventory-user-jwt
wait_for_policy east checkout checkout-user-scope
wait_for_policy east pricing pricing-user-scope
wait_for_policy east inventory inventory-user-scope
wait_for_policy west pricing pricing-user-scope
wait_for_policy west inventory inventory-user-scope

token_pf_log="$(mktemp -t mesh-loop-phase14-token.XXXXXX.log)"
token_pf_pid="$(start_token_issuer_port_forward "${token_pf_log}")"
wait_for_token_issuer
print_token_claims user valid

gateway_pf_log="$(mktemp -t mesh-loop-phase14-gateway.XXXXXX.log)"
gateway_pf_pid="$(start_authz_gateway_port_forward "${gateway_pf_log}")"
wait_for_authz_gateway

base_url="http://127.0.0.1:${AUTHZ_GATEWAY_PORT}/authz-demo"
body_file="$(mktemp -t mesh-loop-phase14-body.XXXXXX.json)"

status="$(curl_status "${base_url}?customer_id=c-456" "" "${body_file}")"
[[ "${status}" != "200" ]] || fail "missing token unexpectedly reached checkout"
pass "missing token is denied at ingress (${status})"

bad_token="$(token user wrong-issuer)"
status="$(curl_status "${base_url}?customer_id=c-456" "${bad_token}" "${body_file}")"
[[ "${status}" != "200" ]] || fail "wrong issuer token unexpectedly reached checkout"
pass "wrong issuer token is denied at ingress (${status})"

bad_token="$(token user wrong-audience)"
status="$(curl_status "${base_url}?customer_id=c-456" "${bad_token}" "${body_file}")"
[[ "${status}" != "200" ]] || fail "wrong audience token unexpectedly reached checkout"
pass "wrong audience token is denied at ingress (${status})"

bad_token="$(token user missing-edge-scope)"
status="$(curl_status "${base_url}?customer_id=c-456" "${bad_token}" "${body_file}")"
[[ "${status}" != "200" ]] || fail "missing edge scope unexpectedly reached checkout"
pass "missing checkout:order scope is denied at ingress (${status})"

valid_token="$(token user valid)"
valid_ready=0
for _ in {1..20}; do
  status="$(curl_status "${base_url}?customer_id=c-456" "${valid_token}" "${body_file}")"
  if [[ "${status}" == "200" ]] &&
    [[ "$(downstream_status "${body_file}" pricing)" == "200" ]] &&
    [[ "$(downstream_status "${body_file}" inventory)" == "200" ]]; then
    valid_ready=1
    break
  fi
  sleep 1
done
[[ "${valid_ready}" == "1" ]] || fail "valid user token did not reach checkout, pricing, and inventory"
pass "valid user token reaches checkout, pricing, and inventory"

status="$(curl_status "${base_url}?customer_id=c-456&forward_token=false" "${valid_token}" "${body_file}")"
[[ "${status}" == "200" ]] || fail "checkout did not answer dropped-token scenario"
[[ "$(downstream_status "${body_file}" pricing)" != "200" ]] ||
  fail "pricing allowed downstream call without forwarded token"
[[ "$(downstream_status "${body_file}" inventory)" != "200" ]] ||
  fail "inventory allowed downstream call without forwarded token"
pass "downstream waypoints deny when checkout drops the user token"

bad_token="$(token user missing-downstream-scope)"
status="$(curl_status "${base_url}?customer_id=c-456" "${bad_token}" "${body_file}")"
[[ "${status}" == "200" ]] || fail "checkout did not answer missing downstream scope scenario"
[[ "$(downstream_status "${body_file}" pricing)" != "200" ]] ||
  fail "pricing allowed token without pricing:read"
[[ "$(downstream_status "${body_file}" inventory)" != "200" ]] ||
  fail "inventory allowed token without inventory:read"
pass "downstream waypoints deny missing downstream scopes"

bad_token="$(token user wrong-tenant)"
wrong_tenant_ready=0
for _ in {1..20}; do
  status="$(curl_status "${base_url}?customer_id=c-456" "${bad_token}" "${body_file}")"
  if [[ "${status}" == "200" ]] &&
    [[ "$(downstream_status "${body_file}" pricing)" == "200" ]] &&
    python3 - "${body_file}" <<'PY'
import json
import sys

payload = json.load(open(sys.argv[1]))
for item in payload.get("downstream", []):
    if item.get("name") != "inventory":
        continue
    body = item.get("body") or {}
    if item.get("status") == 403 and body.get("error") == "inventory authorization denied":
        raise SystemExit(0)
raise SystemExit(1)
PY
  then
    wrong_tenant_ready=1
    break
  fi
  sleep 1
done
[[ "${wrong_tenant_ready}" == "1" ]] ||
  fail "inventory app did not return tenant/customer authorization denial"
pass "inventory app performs tenant/customer authorization after mesh checks"

ensure_curl_pod
direct_token="$(token user valid)"
kubectl --context kind-east -n traffic-gen exec mesh-loop-authz-curl -- \
  curl -sS -o /tmp/direct-inventory-body.json -w '%{http_code}' \
  -H "Authorization: Bearer ${direct_token}" \
  --max-time 10 \
  "http://inventory.inventory.svc.cluster.local:8080/stock?customer_id=c-456" \
  >/tmp/mesh-loop-direct-inventory-status.txt
direct_status="$(cat /tmp/mesh-loop-direct-inventory-status.txt)"
[[ "${direct_status}" != "200" ]] || fail "unapproved workload reached inventory with valid token"
pass "valid token from unapproved workload is denied by downstream waypoint (${direct_status})"

kubectl --context kind-east -n inventory logs deployment/inventory --tail=100 | \
  grep -F "inventory authorization denied" >/dev/null ||
  fail "inventory app did not log the wrong-tenant authorization denial"
pass "inventory logs include application-level authorization denial"

pass "phase14 end-user JWT and OAuth-scope demo"
