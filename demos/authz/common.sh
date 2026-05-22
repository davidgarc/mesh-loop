#!/usr/bin/env bash
set -euo pipefail

AUTHZ_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${AUTHZ_DIR}/../.." && pwd)"
# shellcheck source=../../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

TOKEN_ISSUER_PORT="${TOKEN_ISSUER_PORT:-28081}"
AUTHZ_GATEWAY_PORT="${AUTHZ_GATEWAY_PORT:-28080}"

pass() {
  printf 'PASS %s\n' "$*"
}

fail() {
  printf 'FAIL %s\n' "$*" >&2
  exit 1
}

json_field() {
  local json="$1"
  local field="$2"
  python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "${json}" "${field}"
}

content_sha() {
  local path="$1"
  local response

  if response="$(gitea_api GET "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${path}?ref=main" 2>/dev/null)"; then
    json_field "${response}" sha
  fi
}

json_payload_for_file() {
  local path="$1"
  local file="$2"
  local message="$3"
  local sha="${4:-}"

  python3 - "${path}" "${file}" "${message}" "${sha}" <<'PY'
import base64
import json
import sys

path, file_path, message, sha = sys.argv[1:5]
payload = {
    "branch": "main",
    "message": message,
    "content": base64.b64encode(open(file_path, "rb").read()).decode(),
}
if sha:
    payload["sha"] = sha
print(json.dumps(payload))
PY
}

commit_manifest() {
  local runtime_path="$1"
  local source_file="$2"
  local message="$3"
  local sha
  local payload
  local method="POST"

  sha="$(content_sha "${runtime_path}" || true)"
  if [[ -n "${sha}" ]]; then
    method="PUT"
  fi
  payload="$(json_payload_for_file "${runtime_path}" "${source_file}" "${message}" "${sha}")"
  gitea_api "${method}" "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${runtime_path}" \
    "${payload}" >/dev/null
  pass "committed ${runtime_path} to runtime Git"
}

delete_manifest_if_exists() {
  local runtime_path="$1"
  local message="$2"
  local sha
  local payload

  sha="$(content_sha "${runtime_path}" || true)"
  if [[ -z "${sha}" ]]; then
    return 0
  fi

  payload="$(
    python3 - "${message}" "${sha}" <<'PY'
import json
import sys

message, sha = sys.argv[1:3]
print(json.dumps({"branch": "main", "message": message, "sha": sha}))
PY
  )"
  gitea_api DELETE "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${runtime_path}" \
    "${payload}" >/dev/null
  pass "removed ${runtime_path} from runtime Git"
}

clean_portal_pricing_grants() {
  local cluster
  local path

  for cluster in east west; do
    for path in \
      "mesh-policies/${cluster}/pricing/from-checkout.yaml" \
      "mesh-policies/${cluster}/pricing/from-checkout-ztunnel.yaml" \
      "mesh-policies/${cluster}/pricing/from-checkout-crosscluster.yaml"; do
      delete_manifest_if_exists "${path}" "authz demo: remove broad checkout grant"
    done
  done
}

wait_for_app() {
  local app="$1"
  local sync_status=""
  local health_status=""

  for _ in {1..120}; do
    sync_status="$(
      kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" \
        -o jsonpath='{.status.sync.status}' 2>/dev/null || true
    )"
    health_status="$(
      kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" \
        -o jsonpath='{.status.health.status}' 2>/dev/null || true
    )"
    if [[ "${sync_status}" == "Synced" && "${health_status}" == "Healthy" ]]; then
      pass "Argo CD app ${app} is Synced and Healthy"
      return 0
    fi
    sleep 2
  done

  fail "Argo CD app ${app} sync=${sync_status:-unset} health=${health_status:-unset}"
}

refresh_policy_appset() {
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" annotate applications.argoproj.io \
    -l mesh-loop.dev/generated-by=mesh-policies-appset \
    argocd.argoproj.io/refresh=hard \
    --overwrite >/dev/null 2>&1 || true
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" annotate applicationset mesh-loop-policies \
    argocd.argoproj.io/application-set-refresh=true \
    "mesh-loop.dev/reconcile-at=$(date +%s)" --overwrite >/dev/null 2>&1 || true
}

wait_for_policy() {
  local cluster="$1"
  local namespace="$2"
  local name="$3"

  for _ in {1..90}; do
    if kubectl --context "kind-${cluster}" -n "${namespace}" get authorizationpolicy "${name}" \
      >/dev/null 2>&1; then
      pass "${cluster}/${namespace} AuthorizationPolicy ${name} is present"
      return 0
    fi
    sleep 2
  done
  fail "${cluster}/${namespace} AuthorizationPolicy ${name} did not appear"
}

wait_for_request_authn() {
  local cluster="$1"
  local namespace="$2"
  local name="$3"

  for _ in {1..90}; do
    if kubectl --context "kind-${cluster}" -n "${namespace}" get requestauthentication "${name}" \
      >/dev/null 2>&1; then
      pass "${cluster}/${namespace} RequestAuthentication ${name} is present"
      return 0
    fi
    sleep 2
  done
  fail "${cluster}/${namespace} RequestAuthentication ${name} did not appear"
}

gateway_ip() {
  local ip=""

  for _ in {1..90}; do
    ip="$(
      kubectl --context kind-east -n checkout get gateway mesh-authz-ingress \
        -o jsonpath='{.status.addresses[0].value}' 2>/dev/null || true
    )"
    if [[ -n "${ip}" ]]; then
      printf '%s\n' "${ip}"
      return 0
    fi
    sleep 2
  done
  return 1
}

start_token_issuer_port_forward() {
  local log_file="$1"

  kubectl --context kind-east -n authz-system port-forward \
    svc/mesh-token-issuer "${TOKEN_ISSUER_PORT}:8080" >"${log_file}" 2>&1 &
  printf '%s\n' "$!"
}

start_authz_gateway_port_forward() {
  local log_file="$1"

  kubectl --context kind-east -n checkout port-forward \
    svc/mesh-authz-ingress-istio "${AUTHZ_GATEWAY_PORT}:80" >"${log_file}" 2>&1 &
  printf '%s\n' "$!"
}

wait_for_token_issuer() {
  for _ in {1..60}; do
    if curl -fsS "http://127.0.0.1:${TOKEN_ISSUER_PORT}/healthz" >/dev/null 2>&1; then
      pass "token issuer is reachable through port-forward"
      return 0
    fi
    sleep 1
  done
  fail "token issuer did not become reachable"
}

wait_for_authz_gateway() {
  local status=""

  for _ in {1..60}; do
    status="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 2 \
      "http://127.0.0.1:${AUTHZ_GATEWAY_PORT}/__mesh_loop_probe" 2>/dev/null || true)"
    if [[ "${status}" =~ ^[0-9]{3}$ && "${status}" != "000" ]]; then
      pass "authz ingress gateway is reachable through port-forward (${status})"
      return 0
    fi
    sleep 1
  done
  fail "authz ingress gateway did not become reachable"
}

token() {
  local profile="$1"
  local fixture="$2"
  local response

  response="$(
    curl -fsS \
      "http://127.0.0.1:${TOKEN_ISSUER_PORT}/token?profile=${profile}&fixture=${fixture}"
  )"
  python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["token"])' <<<"${response}"
}

print_token_claims() {
  local profile="$1"
  local fixture="$2"
  local response

  response="$(
    curl -fsS \
      "http://127.0.0.1:${TOKEN_ISSUER_PORT}/token?profile=${profile}&fixture=${fixture}"
  )"
  python3 -c '
import json
import sys

payload = json.loads(sys.argv[1])
claims = payload["claims"]
safe = {
    key: claims[key]
    for key in sorted(claims)
    if key not in {"iat", "nbf", "exp"}
}
print(json.dumps({"profile": payload["profile"], "fixture": payload["fixture"], "claims": safe}, sort_keys=True))
' "${response}"
}

curl_status() {
  local url="$1"
  local token_value="${2:-}"
  local body_file="$3"

  if [[ -n "${token_value}" ]]; then
    curl -sS -o "${body_file}" -w '%{http_code}' \
      -H "Authorization: Bearer ${token_value}" \
      --max-time 10 \
      "${url}"
  else
    curl -sS -o "${body_file}" -w '%{http_code}' \
      --max-time 10 \
      "${url}"
  fi
}

downstream_status() {
  local body_file="$1"
  local name="$2"

  python3 - "${body_file}" "${name}" <<'PY'
import json
import sys

payload = json.load(open(sys.argv[1]))
name = sys.argv[2]
for item in payload.get("downstream", []):
    if item.get("name") == name:
        print(item.get("status", 0))
        raise SystemExit(0)
print(0)
PY
}

ensure_curl_pod() {
  local phase
  local ready

  phase="$(
    kubectl --context kind-east -n traffic-gen get pod mesh-loop-authz-curl \
      -o jsonpath='{.status.phase}' 2>/dev/null || true
  )"
  ready="$(
    kubectl --context kind-east -n traffic-gen get pod mesh-loop-authz-curl \
      -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null || true
  )"
  if [[ "${phase}" == "Running" && "${ready}" == "true" ]]; then
    return 0
  fi

  kubectl --context kind-east -n traffic-gen delete pod mesh-loop-authz-curl \
    --ignore-not-found=true --wait=true >/dev/null
  kubectl --context kind-east -n traffic-gen run mesh-loop-authz-curl \
    --image=curlimages/curl:8.16.0 \
    --restart=Never \
    --command -- sleep 3600 >/dev/null
  kubectl --context kind-east -n traffic-gen wait --for=condition=Ready \
    pod/mesh-loop-authz-curl --timeout=180s >/dev/null
}
