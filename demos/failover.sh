#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl
require_cmd curl
require_cmd node

MODE="${1:-failover}"
PORTAL_API_PORT="${PORTAL_API_PORT:-28080}"
PORTAL_API_URL="http://127.0.0.1:${PORTAL_API_PORT}"
CURL_POD="${CURL_POD:-phase10-curl}"
PRICING_URL="${PRICING_URL:-http://pricing.pricing.svc.cluster.local:8080/whoami}"
EAST_PRICING_APP_PATH="apps/east/pricing/app.yaml"
TRACE_CALLS="${TRACE_CALLS:-30}"
FAILOVER_CALLS="${FAILOVER_CALLS:-120}"
CALL_DELAY_SECONDS="${CALL_DELAY_SECONDS:-0.2}"
CURL_RETRIES="${CURL_RETRIES:-1}"
CURL_RETRY_DELAY_SECONDS="${CURL_RETRY_DELAY_SECONDS:-0}"
CURL_MAX_TIME_SECONDS="${CURL_MAX_TIME_SECONDS:-3}"
GATEWAY_SELECTOR="gateway.networking.k8s.io/gateway-name=istio-eastwestgateway"

cleanup() {
  if [[ "${east_pricing_scaled_down:-0}" == "1" ]]; then
    set_east_pricing_replicas 1 >/dev/null 2>&1 || true
    refresh_pricing_app >/dev/null 2>&1 || true
  fi
  if [[ -n "${portal_api_pf_pid:-}" ]]; then
    kill "${portal_api_pf_pid}" >/dev/null 2>&1 || true
    wait "${portal_api_pf_pid}" 2>/dev/null || true
  fi
  if [[ -n "${gitea_pf_pid:-}" ]]; then
    kill "${gitea_pf_pid}" >/dev/null 2>&1 || true
    wait "${gitea_pf_pid}" 2>/dev/null || true
  fi
  kubectl --context kind-east -n checkout delete pod "${CURL_POD}" \
    --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
  kubectl --context kind-east -n pricing scale deployment/pricing --replicas=1 \
    >/dev/null 2>&1 || true
  rm -f "${portal_api_pf_log:-}" "${gitea_pf_log:-}"
}

pass() {
  printf 'PASS %s\n' "$*"
}

fail() {
  printf 'FAIL %s\n' "$*" >&2
  exit 1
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

wait_for_policy_present() {
  local cluster="$1"
  local policy="$2"

  for _ in {1..90}; do
    if kubectl --context "kind-${cluster}" -n pricing get authorizationpolicy "${policy}" \
      >/dev/null 2>&1; then
      pass "AuthorizationPolicy ${policy} is applied in ${cluster}/pricing"
      return 0
    fi
    sleep 2
  done
  fail "AuthorizationPolicy ${policy} was not applied in ${cluster}/pricing"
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
      "${PORTAL_API_URL}${path}"
  else
    curl -fsS \
      -X "${method}" \
      -H "X-Persona: team-pricing" \
      "${PORTAL_API_URL}${path}"
  fi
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

extract_pricing_field() {
  local field="$1"

  node -e '
    const field = process.argv[1];
    let body = "";
    process.stdin.on("data", (chunk) => { body += chunk; });
    process.stdin.on("end", () => {
      try {
        const lines = body
          .split(/\r?\n/)
          .map((line) => line.trim())
          .filter(Boolean)
          .reverse();
        const json = lines.find((line) => line.startsWith("{") && line.endsWith("}") && line.includes("\"app\":\"pricing\"")) || body;
        const parsed = JSON.parse(json);
        process.stdout.write(parsed[field] || "unknown");
      } catch {
        process.exit(1);
      }
    });
  ' "${field}"
}

extract_cluster() {
  extract_pricing_field cluster
}

platform_ready() {
  local app
  local sync_status
  local health_status
  local apps=(
    portal-api
    app-east-checkout
    app-east-pricing
    app-west-pricing
    mesh-policy-east-pricing
    mesh-policy-west-pricing
  )

  for app in "${apps[@]}"; do
    sync_status="$(
      kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" \
        -o jsonpath='{.status.sync.status}' 2>/dev/null || true
    )"
    health_status="$(
      kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" \
        -o jsonpath='{.status.health.status}' 2>/dev/null || true
    )"
    [[ "${sync_status}" == "Synced" && "${health_status}" == "Healthy" ]] || return 1
  done

  kubectl --context kind-east -n pricing get gateway pricing-waypoint >/dev/null 2>&1 || return 1
  kubectl --context kind-west -n pricing get gateway pricing-waypoint >/dev/null 2>&1 || return 1
}

ensure_platform() {
  if [[ "${MESH_LOOP_SKIP_UP:-0}" == "1" ]]; then
    pass "platform bring-up skipped by MESH_LOOP_SKIP_UP"
    return 0
  fi

  if platform_ready; then
    pass "platform is already up; preserving runtime Git"
    return 0
  fi

  if make up; then
    pass "platform is up"
  else
    fail "platform did not come up"
  fi
}

start_portal_api_port_forward() {
  portal_api_pf_log="$(mktemp -t mesh-loop-phase10-api-pf.XXXXXX.log)"
  kubectl --context kind-mgmt -n portal port-forward svc/portal-api "${PORTAL_API_PORT}:80" \
    >"${portal_api_pf_log}" 2>&1 &
  portal_api_pf_pid="$!"

  if wait_for_http "${PORTAL_API_URL}/healthz"; then
    pass "portal API is reachable through port-forward"
    return 0
  fi

  cat "${portal_api_pf_log}" >&2 || true
  fail "portal API was not reachable through port-forward"
}

start_runtime_git_port_forward() {
  gitea_pf_log="$(mktemp -t mesh-loop-phase10-gitea-pf.XXXXXX.log)"
  gitea_pf_pid="$(start_gitea_port_forward "${gitea_pf_log}")"
  wait_for_gitea_http
  pass "Gitea is reachable through port-forward"
}

set_east_pricing_replicas() {
  local replicas="$1"
  local response
  local payload

  response="$(gitea_api GET "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${EAST_PRICING_APP_PATH}?ref=main")"
  payload="$(
    node -e '
      const body = JSON.parse(process.argv[1]);
      const replicas = process.argv[2];
      const content = Buffer.from(body.content, "base64").toString("utf8");
      const updated = content.replace(/(\n  replicas: )\d+/, `$1${replicas}`);
      if (updated === content && !content.includes(`\n  replicas: ${replicas}`)) {
        process.exit(1);
      }
      process.stdout.write(JSON.stringify({
        branch: "main",
        message: `phase-10: set east pricing replicas ${replicas}`,
        content: Buffer.from(updated).toString("base64"),
        sha: body.sha,
      }));
    ' "${response}" "${replicas}"
  )"

  gitea_api PUT "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${EAST_PRICING_APP_PATH}" \
    "${payload}" >/dev/null
  pass "committed east pricing replicas=${replicas} to runtime Git"
}

refresh_pricing_app() {
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" annotate application app-east-pricing \
    argocd.argoproj.io/refresh=hard --overwrite >/dev/null
}

wait_for_east_pricing_replicas() {
  local desired="$1"
  local spec_replicas
  local ready_replicas

  for _ in {1..120}; do
    spec_replicas="$(
      kubectl --context kind-east -n pricing get deployment/pricing \
        -o jsonpath='{.spec.replicas}' 2>/dev/null || true
    )"
    ready_replicas="$(
      kubectl --context kind-east -n pricing get deployment/pricing \
        -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true
    )"
    ready_replicas="${ready_replicas:-0}"
    if [[ "${spec_replicas}" == "${desired}" && "${ready_replicas}" == "${desired}" ]]; then
      pass "east pricing has ${desired} ready replicas"
      return 0
    fi
    sleep 2
  done

  fail "east pricing did not reach ${desired} ready replicas"
}

ensure_grant() {
  local callee_cluster="$1"
  local apps_json
  local checkout_id
  local pricing_id
  local request_payload
  local request_response
  local request_id
  local approve_response
  local approve_status

  if kubectl --context "kind-${callee_cluster}" -n pricing get authorizationpolicy from-checkout \
    >/dev/null 2>&1 &&
    kubectl --context "kind-${callee_cluster}" -n pricing get authorizationpolicy from-checkout-ztunnel \
      >/dev/null 2>&1 &&
    { [[ "${callee_cluster}" == "east" ]] ||
      kubectl --context "kind-${callee_cluster}" -n pricing get authorizationpolicy \
        from-checkout-crosscluster >/dev/null 2>&1; }; then
    pass "checkout to pricing in ${callee_cluster} is already approved"
    return 0
  fi

  apps_json="$(portal_api GET /apps)"
  checkout_id="$(app_id "${apps_json}" checkout east)"
  pricing_id="$(app_id "${apps_json}" pricing "${callee_cluster}")"

  request_payload='{"caller_app_id":'"${checkout_id}"',"callee_app_id":'"${pricing_id}"',"port":8080,"path":"/whoami","justification":"Phase 10 failover demo needs checkout to reach pricing in '"${callee_cluster}"'"}'
  request_response="$(portal_api POST /access-requests "${request_payload}")"
  request_id="$(json_field "${request_response}" id)"
  approve_response="$(portal_api POST "/access-requests/${request_id}/approve" '{"comment":"Approved for Phase 10 failover demo"}')"
  approve_status="$(json_field "${approve_response}" status)"

  if [[ "${approve_status}" != "APPROVED" ]]; then
    fail "portal approval for pricing in ${callee_cluster} returned ${approve_status}"
  fi

  pass "portal approved checkout to pricing in ${callee_cluster}"
  wait_for_policy_present "${callee_cluster}" from-checkout
  wait_for_policy_present "${callee_cluster}" from-checkout-ztunnel
  if [[ "${callee_cluster}" != "east" ]]; then
    wait_for_policy_present "${callee_cluster}" from-checkout-crosscluster
  fi
}

rollout_eastwest_gateway() {
  local cluster="$1"

  ensure_eastwest_gateway_ready "${cluster}"

  kubectl --context "kind-${cluster}" -n istio-system rollout restart deployment \
    -l "${GATEWAY_SELECTOR}" >/dev/null
  kubectl --context "kind-${cluster}" -n istio-system rollout status deployment \
    -l "${GATEWAY_SELECTOR}" --timeout=180s >/dev/null
  pass "${cluster} east-west gateway is rolled out"
}

restart_ztunnel() {
  local cluster="$1"

  kubectl --context "kind-${cluster}" -n istio-system rollout restart daemonset/ztunnel >/dev/null
  kubectl --context "kind-${cluster}" -n istio-system rollout status daemonset/ztunnel \
    --timeout=180s >/dev/null
  pass "${cluster} ztunnel is rolled out"
}

prepare_pricing_deployment() {
  local cluster="$1"

  kubectl --context "kind-${cluster}" -n pricing scale deployment/pricing --replicas=1 >/dev/null
  kubectl --context "kind-${cluster}" -n pricing rollout status deployment/pricing \
    --timeout=180s >/dev/null
  kubectl --context "kind-${cluster}" -n pricing rollout restart deployment/pricing >/dev/null
  kubectl --context "kind-${cluster}" -n pricing rollout status deployment/pricing \
    --timeout=180s >/dev/null
  pass "${cluster} pricing deployment is ready"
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
    curl -fsS \
      --retry "${CURL_RETRIES}" \
      --retry-all-errors \
      --retry-delay "${CURL_RETRY_DELAY_SECONDS}" \
      --connect-timeout 2 \
      --max-time "${CURL_MAX_TIME_SECONDS}" \
      "${PRICING_URL}"
}

wait_for_pricing_route_stable() {
  local consecutive_successes=0
  local response

  for _ in {1..60}; do
    if response="$(curl_pricing 2>&1)" && [[ "${response}" == *'"app":"pricing"'* ]]; then
      consecutive_successes=$((consecutive_successes + 1))
      if [[ "${consecutive_successes}" -ge 5 ]]; then
        pass "checkout to pricing route is stable"
        return 0
      fi
    else
      consecutive_successes=0
    fi
    sleep 1
  done

  fail "checkout to pricing route did not become stable"
}

run_call_loop() {
  local label="$1"
  local call_count="$2"
  local success=0
  local failure=0
  local east_hits=0
  local west_hits=0
  local other_hits=0
  local response
  local cluster
  local rate_basis_points

  printf 'INFO %s: issuing %s calls to %s\n' "${label}" "${call_count}" "${PRICING_URL}"
  for i in $(seq 1 "${call_count}"); do
    if response="$(curl_pricing 2>&1)" && [[ "${response}" == *'"app":"pricing"'* ]]; then
      success=$((success + 1))
      cluster="$(printf '%s' "${response}" | extract_cluster 2>/dev/null || true)"
      case "${cluster}" in
        east) east_hits=$((east_hits + 1)) ;;
        west) west_hits=$((west_hits + 1)) ;;
        *) other_hits=$((other_hits + 1)) ;;
      esac
      printf 'CALL %03d OK cluster=%s pod=%s\n' \
        "${i}" \
        "${cluster:-unknown}" \
        "$(printf '%s' "${response}" | extract_pricing_field pod 2>/dev/null || printf 'unknown')"
    else
      failure=$((failure + 1))
      printf 'CALL %03d FAIL %s\n' "${i}" "${response//$'\n'/ }"
    fi
    sleep "${CALL_DELAY_SECONDS}"
  done

  LOOP_SUCCESS="${success}"
  LOOP_FAILURE="${failure}"
  LOOP_EAST_HITS="${east_hits}"
  LOOP_WEST_HITS="${west_hits}"
  LOOP_OTHER_HITS="${other_hits}"

  rate_basis_points=$((success * 10000 / call_count))
  printf 'INFO %s result: success=%s failure=%s east=%s west=%s other=%s success_rate=%s.%02d%%\n' \
    "${label}" \
    "${success}" \
    "${failure}" \
    "${east_hits}" \
    "${west_hits}" \
    "${other_hits}" \
    "$((rate_basis_points / 100))" \
    "$((rate_basis_points % 100))"
  log "$(printf '%s: %d calls — east: %d, west: %d, other: %d, failures: %d (success_rate=%d.%02d%%)' \
    "${label}" \
    "${call_count}" \
    "${east_hits}" \
    "${west_hits}" \
    "${other_hits}" \
    "${failure}" \
    "$((rate_basis_points / 100))" \
    "$((rate_basis_points % 100))")"
}

scale_east_pricing_to_zero() {
  set_east_pricing_replicas 0
  east_pricing_scaled_down=1
  refresh_pricing_app
  wait_for_east_pricing_replicas 0
  pass "east pricing is scaled to zero through GitOps"
}

run_trace_demo() {
  run_call_loop "global-discovery trace" "${TRACE_CALLS}"
  if [[ "${LOOP_SUCCESS}" -lt 1 ]]; then
    fail "pricing trace had no successful responses"
  fi
  pass "pricing trace completed with responses from checkout namespace"
}

run_failover_demo() {
  local total

  run_call_loop "pre-failover warmup" 10
  if [[ "${LOOP_SUCCESS}" -lt 10 ]]; then
    fail "pre-failover warmup did not complete successfully"
  fi

  scale_east_pricing_to_zero
  run_call_loop "failover transition" "${FAILOVER_CALLS}"

  total=$((LOOP_SUCCESS + LOOP_FAILURE))
  if (( LOOP_SUCCESS * 100 < total * 99 )); then
    fail "failover success rate below 99% (${LOOP_SUCCESS}/${total})"
  fi
  if [[ "${LOOP_WEST_HITS}" -lt 1 ]]; then
    fail "failover produced no west pricing responses"
  fi
  if [[ "${LOOP_EAST_HITS}" -gt 0 ]]; then
    fail "failover still received east pricing responses after east scaled to zero"
  fi
  if [[ "${LOOP_WEST_HITS}" -ne "${LOOP_SUCCESS}" ]]; then
    fail "failover had ${LOOP_OTHER_HITS} successful responses from an unknown cluster"
  fi

  pass "failover success rate stayed at or above 99% (${LOOP_SUCCESS}/${total})"
  pass "all successful post-failover calls came from west pricing"
}

trap cleanup EXIT

case "${MODE}" in
  failover | trace) ;;
  *) fail "unknown mode ${MODE}; expected failover or trace" ;;
esac

ensure_platform
wait_for_app portal-api
wait_for_app app-east-checkout
wait_for_app app-east-pricing
wait_for_app app-west-pricing
wait_for_app mesh-policy-east-pricing
wait_for_app mesh-policy-west-pricing
start_portal_api_port_forward
start_runtime_git_port_forward
ensure_grant east
ensure_grant west
restart_ztunnel east
restart_ztunnel west
rollout_eastwest_gateway east
rollout_eastwest_gateway west
prepare_pricing_deployment east
prepare_pricing_deployment west
ensure_curl_pod
wait_for_pricing_route_stable

if [[ "${MODE}" == "trace" ]]; then
  run_trace_demo
else
  run_failover_demo
fi
