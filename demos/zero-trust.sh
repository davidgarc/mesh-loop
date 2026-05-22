#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl
require_cmd curl
require_cmd npm
require_cmd node

PORTAL_WEB_PORT="${PORTAL_WEB_PORT:-23000}"
PORTAL_WEB_URL="http://127.0.0.1:${PORTAL_WEB_PORT}"
PLAYWRIGHT_BROWSERS_PATH="${PLAYWRIGHT_BROWSERS_PATH:-/tmp/mesh-loop-playwright-browsers}"
NPM_CONFIG_CACHE="${NPM_CONFIG_CACHE:-/tmp/mesh-loop-npm-cache}"
CURL_POD="phase09-curl"
APPROVED_POLICY_PATH="mesh-policies/east/pricing/from-checkout.yaml"
APPROVED_POLICY_PATH_WEST="mesh-policies/west/pricing/from-checkout.yaml"
DENIED_POLICY_PATH="mesh-policies/east/pricing/from-inventory.yaml"
PRICING_URL="http://pricing.pricing.svc.cluster.local:8080/whoami"
export PLAYWRIGHT_BROWSERS_PATH
export NPM_CONFIG_CACHE

cleanup() {
  if [[ -n "${portal_web_pf_pid:-}" ]]; then
    kill "${portal_web_pf_pid}" >/dev/null 2>&1 || true
    wait "${portal_web_pf_pid}" 2>/dev/null || true
  fi
  if [[ -n "${gitea_pf_pid:-}" ]]; then
    kill "${gitea_pf_pid}" >/dev/null 2>&1 || true
    wait "${gitea_pf_pid}" 2>/dev/null || true
  fi
  kubectl --context kind-east -n checkout delete pod "${CURL_POD}" \
    --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
  rm -f "${portal_web_pf_log:-}" "${gitea_pf_log:-}" "${curl_output:-}" "${gitea_response:-}"
  rm -rf "${portal_web_build_dir:-}" "${playwright_output_dir:-}"
}

pass() {
  printf 'PASS %s\n' "$*"
}

fail() {
  printf 'FAIL %s\n' "$*" >&2
  exit 1
}

wait_for_app() {
  local app="$1"
  local sync_status=""
  local health_status=""

  for _ in {1..180}; do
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
    sleep 5
  done

  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" describe application "${app}" || true
  fail "Argo CD app ${app} sync=${sync_status:-unset} health=${health_status:-unset}"
}

wait_for_http() {
  local url="$1"

  for _ in {1..60}; do
    if curl -fsS "${url}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  return 1
}

refresh_policy_apps() {
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" annotate applications.argoproj.io \
    -l mesh-loop.dev/generated-by=mesh-policies-appset \
    argocd.argoproj.io/refresh=hard \
    --overwrite >/dev/null 2>&1 || true
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" annotate applicationset mesh-loop-policies \
    argocd.argoproj.io/application-set-refresh=true \
    "mesh-loop.dev/reconcile-at=$(date +%s)" --overwrite >/dev/null 2>&1 || true
}

wait_for_policy_present() {
  local policy="$1"
  local cluster="${2:-east}"
  local context="kind-${cluster}"

  for _ in {1..90}; do
    if kubectl --context "${context}" -n pricing get authorizationpolicy "${policy}" \
      >/dev/null 2>&1; then
      pass "AuthorizationPolicy ${policy} is applied in ${cluster}/pricing"
      return 0
    fi
    sleep 2
  done
  fail "AuthorizationPolicy ${policy} was not applied in ${cluster}/pricing"
}

wait_for_policy_absent() {
  local policy="$1"
  local cluster="${2:-east}"
  local context="kind-${cluster}"

  for _ in {1..90}; do
    if ! kubectl --context "${context}" -n pricing get authorizationpolicy "${policy}" \
      >/dev/null 2>&1; then
      pass "AuthorizationPolicy ${policy} is absent from ${cluster}/pricing"
      return 0
    fi
    sleep 2
  done
  fail "AuthorizationPolicy ${policy} still exists in ${cluster}/pricing"
}

ensure_curl_pod() {
  kubectl --context kind-east -n checkout delete pod "${CURL_POD}" \
    --ignore-not-found=true --wait=true >/dev/null
  kubectl --context kind-east -n checkout run "${CURL_POD}" \
    --image=curlimages/curl:8.16.0 \
    --restart=Never \
    --command -- sleep 3600 >/dev/null
  kubectl --context kind-east -n checkout wait --for=condition=Ready "pod/${CURL_POD}" \
    --timeout=180s >/dev/null
  pass "curl pod is ready in checkout namespace"
}

curl_pricing() {
  kubectl --context kind-east -n checkout exec "${CURL_POD}" -- \
    curl -fsS --max-time 5 "${PRICING_URL}"
}

wait_for_pricing_denied() {
  local label="$1"

  for _ in {1..60}; do
    if ! curl_pricing >"${curl_output}" 2>&1; then
      pass "${label}"
      return 0
    fi
    if ! grep -q '"app":"pricing"' "${curl_output}"; then
      pass "${label}"
      return 0
    fi
    sleep 2
  done
  cat "${curl_output}" >&2 || true
  fail "${label}"
}

wait_for_pricing_allowed() {
  for _ in {1..90}; do
    if curl_pricing >"${curl_output}" 2>&1 && grep -q '"app":"pricing"' "${curl_output}"; then
      pass "checkout namespace can call pricing after approval"
      return 0
    fi
    sleep 2
  done
  cat "${curl_output}" >&2 || true
  fail "checkout namespace could not call pricing after approval"
}

json_field() {
  local json="$1"
  local field="$2"

  node -e 'const value = JSON.parse(process.argv[1])[process.argv[2]]; if (value === undefined) process.exit(1); console.log(value);' \
    "${json}" "${field}"
}

app_id() {
  local apps_json="$1"
  local name="$2"
  local cluster="$3"

  node -e '
    const apps = JSON.parse(process.argv[1]);
    const app = apps.find((item) => item.name === process.argv[2] && item.cluster === process.argv[3]);
    if (!app) process.exit(1);
    console.log(app.id);
  ' "${apps_json}" "${name}" "${cluster}"
}

latest_approved_request_id() {
  local requests_json="$1"
  local caller_id="$2"
  local callee_id="$3"

  node -e '
    const requests = JSON.parse(process.argv[1]);
    const caller = Number(process.argv[2]);
    const callee = Number(process.argv[3]);
    const request = requests
      .filter((item) => item.caller_app_id === caller && item.callee_app_id === callee && item.status === "APPROVED")
      .sort((a, b) => b.id - a.id)[0];
    if (!request) process.exit(1);
    console.log(request.id);
  ' "${requests_json}" "${caller_id}" "${callee_id}"
}

portal_api() {
  local method="$1"
  local path="$2"
  local data="${3:-}"

  if [[ -n "${data}" ]]; then
    curl -fsS \
      -X "${method}" \
      -H "Content-Type: application/json" \
      -H "X-Persona: team-pricing" \
      --data "${data}" \
      "${PORTAL_WEB_URL}/api${path}"
  else
    curl -fsS \
      -X "${method}" \
      -H "X-Persona: team-pricing" \
      "${PORTAL_WEB_URL}/api${path}"
  fi
}

assert_gitea_file_present() {
  local path="$1"

  if gitea_api GET "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${path}?ref=main" \
    >"${gitea_response}"; then
    pass "Gitea contains ${path}"
    return 0
  fi
  fail "Gitea does not contain ${path}"
}

assert_gitea_file_absent() {
  local path="$1"

  if gitea_api GET "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${path}?ref=main" \
    >"${gitea_response}" 2>/dev/null; then
    fail "Gitea unexpectedly contains ${path}"
  fi
  pass "Gitea does not contain ${path}"
}

trap cleanup EXIT

curl_output="$(mktemp -t mesh-loop-phase09-curl.XXXXXX)"
gitea_response="$(mktemp -t mesh-loop-phase09-gitea.XXXXXX.json)"

if [[ ! -d portal/web/node_modules ]]; then
  npm --prefix portal/web ci
fi
portal_web_build_dir="$(mktemp -d -t mesh-loop-phase09-web-build.XXXXXX)"
npm --prefix portal/web run build -- \
  --configLoader runner \
  --outDir "${portal_web_build_dir}" \
  --emptyOutDir true
pass "portal web dependencies install and build"

if make up; then
  pass "platform is up"
else
  fail "platform did not come up"
fi

wait_for_app portal-api
wait_for_app portal-web
wait_for_app app-east-checkout
wait_for_app app-east-pricing
wait_for_app mesh-policy-east-pricing
wait_for_app mesh-policy-west-pricing
kubectl --context kind-mgmt -n portal rollout status deployment/portal-web --timeout=180s
kubectl --context kind-mgmt -n portal rollout status deployment/portal-api --timeout=180s
kubectl --context kind-east -n pricing rollout status deployment/pricing --timeout=180s
kubectl --context kind-east -n checkout rollout status deployment/checkout --timeout=180s
pass "portal and sample app deployments are rolled out"

portal_web_pf_log="$(mktemp -t mesh-loop-phase09-web-pf.XXXXXX.log)"
kubectl --context kind-mgmt -n portal port-forward svc/portal-web "${PORTAL_WEB_PORT}:80" \
  >"${portal_web_pf_log}" 2>&1 &
portal_web_pf_pid="$!"

if wait_for_http "${PORTAL_WEB_URL}/"; then
  pass "portal web is reachable through port-forward"
else
  cat "${portal_web_pf_log}" >&2 || true
  fail "portal web was not reachable through port-forward"
fi

if wait_for_http "${PORTAL_WEB_URL}/api/healthz"; then
  pass "portal web proxies /api to portal API"
else
  cat "${portal_web_pf_log}" >&2 || true
  fail "portal web could not proxy /api/healthz"
fi

gitea_pf_log="$(mktemp -t mesh-loop-phase09-gitea-pf.XXXXXX.log)"
gitea_pf_pid="$(start_gitea_port_forward "${gitea_pf_log}")"
wait_for_gitea_http
pass "Gitea is reachable through port-forward"

wait_for_policy_present default-deny east
wait_for_policy_present default-deny west
wait_for_policy_absent from-checkout east
wait_for_policy_absent from-checkout west
assert_gitea_file_absent "${APPROVED_POLICY_PATH}"
assert_gitea_file_absent "${APPROVED_POLICY_PATH_WEST}"

ensure_curl_pod
wait_for_pricing_denied "checkout namespace is denied by default before approval"

npm --prefix portal/web exec -- playwright install chromium
playwright_output_dir="$(mktemp -d -t mesh-loop-phase09-playwright.XXXXXX)"
if PORTAL_BASE_URL="${PORTAL_WEB_URL}" npm --prefix portal/web run test:e2e -- \
  tests/e2e/access-request.spec.ts \
  --project=chromium \
  --output "${playwright_output_dir}"; then
  pass "browser submitted and approved checkout to pricing access"
else
  fail "browser could not submit and approve checkout to pricing access"
fi

apps_json="$(portal_api GET /apps)"
checkout_id="$(app_id "${apps_json}" checkout east)"
pricing_id="$(app_id "${apps_json}" pricing east)"
inventory_id="$(app_id "${apps_json}" inventory east)"

assert_gitea_file_present "${APPROVED_POLICY_PATH}"
assert_gitea_file_present "${APPROVED_POLICY_PATH_WEST}"
refresh_policy_apps
wait_for_policy_present from-checkout east
wait_for_policy_present from-checkout west
wait_for_pricing_allowed

deny_payload='{"caller_app_id":'"${inventory_id}"',"callee_app_id":'"${pricing_id}"',"port":8080,"path":"/whoami","justification":"Phase 9 deny path"}'
deny_response="$(portal_api POST /access-requests "${deny_payload}")"
deny_id="$(json_field "${deny_response}" id)"
deny_update="$(portal_api POST "/access-requests/${deny_id}/deny" '{"comment":"Denied for Phase 9 negative path"}')"
deny_status="$(json_field "${deny_update}" status)"
if [[ "${deny_status}" == "DENIED" ]]; then
  pass "portal denied inventory to pricing request without a Git grant"
else
  fail "portal deny returned status ${deny_status}"
fi
assert_gitea_file_absent "${DENIED_POLICY_PATH}"

requests_json="$(portal_api GET /access-requests)"
approved_request_id="$(latest_approved_request_id "${requests_json}" "${checkout_id}" "${pricing_id}")"
revoke_update="$(portal_api POST "/access-requests/${approved_request_id}/revoke" '{"comment":"Revoked for Phase 9 demo"}')"
revoke_status="$(json_field "${revoke_update}" status)"
if [[ "${revoke_status}" == "REVOKED" ]]; then
  pass "portal revoked checkout to pricing grant"
else
  fail "portal revoke returned status ${revoke_status}"
fi
assert_gitea_file_absent "${APPROVED_POLICY_PATH}"
assert_gitea_file_absent "${APPROVED_POLICY_PATH_WEST}"
wait_for_policy_absent from-checkout east
wait_for_policy_absent from-checkout west
wait_for_pricing_denied "checkout namespace is denied again after revoke"

pass "phase09 zero-trust access-request demo"
