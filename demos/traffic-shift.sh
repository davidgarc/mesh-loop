#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl
require_cmd curl
require_cmd node

EAST_WEIGHT="${1:-}"
WEST_WEIGHT="${2:-}"
SHIFT_FILE="90-traffic-shift.yaml"
CURL_POD="${CURL_POD:-phase10-shift-curl}"
PRICING_URL="${PRICING_URL:-http://pricing.pricing.svc.cluster.local:8080/whoami}"
SHIFT_SAMPLE_CALLS="${SHIFT_SAMPLE_CALLS:-80}"
SHIFT_ROUTE_SETTLE_SECONDS="${SHIFT_ROUTE_SETTLE_SECONDS:-8}"
SHIFT_TOLERANCE_BASIS_POINTS="${SHIFT_TOLERANCE_BASIS_POINTS:-2500}"
CURL_RETRIES="${CURL_RETRIES:-1}"
CURL_RETRY_DELAY_SECONDS="${CURL_RETRY_DELAY_SECONDS:-0}"
CURL_MAX_TIME_SECONDS="${CURL_MAX_TIME_SECONDS:-3}"

cleanup() {
  if [[ -n "${gitea_pf_pid:-}" ]]; then
    kill "${gitea_pf_pid}" >/dev/null 2>&1 || true
    wait "${gitea_pf_pid}" 2>/dev/null || true
  fi
  kubectl --context kind-east -n checkout delete pod "${CURL_POD}" \
    --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
  rm -f "${gitea_pf_log:-}" "${east_manifest:-}" "${west_manifest:-}"
}

pass() {
  printf 'PASS %s\n' "$*"
}

fail() {
  printf 'FAIL %s\n' "$*" >&2
  exit 1
}

validate_weights() {
  if [[ ! "${EAST_WEIGHT}" =~ ^[0-9]+$ || ! "${WEST_WEIGHT}" =~ ^[0-9]+$ ]]; then
    fail "usage: $0 <east-weight> <west-weight>"
  fi
  if (( EAST_WEIGHT < 0 || WEST_WEIGHT < 0 || EAST_WEIGHT + WEST_WEIGHT != 100 )); then
    fail "weights must be non-negative integers that sum to 100"
  fi
}

platform_ready() {
  local app
  local sync_status
  local health_status
  local apps=(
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

start_runtime_git_port_forward() {
  gitea_pf_log="$(mktemp -t mesh-loop-phase10-gitea-pf.XXXXXX.log)"
  gitea_pf_pid="$(start_gitea_port_forward "${gitea_pf_log}")"
  wait_for_gitea_http
  pass "Gitea is reachable through port-forward"
}

wait_for_app_sync() {
  local app="$1"
  local sync_status=""

  for _ in {1..120}; do
    sync_status="$(
      kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" \
        -o jsonpath='{.status.sync.status}' 2>/dev/null || true
    )"
    if [[ "${sync_status}" == "Synced" ]]; then
      pass "Argo CD app ${app} is Synced"
      return 0
    fi
    sleep 2
  done

  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" describe application "${app}" || true
  fail "Argo CD app ${app} did not sync; sync=${sync_status:-unset}"
}

pricing_waypoint_service_name() {
  local cluster="$1"
  local svc_name

  svc_name="$(
    kubectl --context "kind-${cluster}" -n pricing get service \
      -l gateway.networking.k8s.io/gateway-name=pricing-waypoint \
      -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true
  )"
  if [[ -z "${svc_name}" ]]; then
    svc_name="pricing-waypoint"
  fi
  printf '%s\n' "${svc_name}"
}

wait_for_pricing_ready() {
  local cluster="$1"

  kubectl --context "kind-${cluster}" -n pricing rollout status deployment/pricing \
    --timeout=180s >/dev/null
  pass "${cluster} pricing deployment is ready"
}

wait_for_pricing_waypoint() {
  local cluster="$1"
  local context="kind-${cluster}"
  local programmed
  local svc_name

  if ! kubectl --context "${context}" -n pricing get gateway pricing-waypoint >/dev/null 2>&1; then
    fail "${cluster} pricing-waypoint Gateway is missing; refresh app-${cluster}-pricing or run make reset-demo"
  fi

  for attempt in {1..120}; do
    if (( attempt == 1 || attempt % 15 == 0 )); then
      kubectl --context "${context}" -n pricing annotate gateway pricing-waypoint \
        "mesh-loop.dev/reconcile-at=$(date +%s)" --overwrite >/dev/null 2>&1 || true
    fi

    programmed="$(
      kubectl --context "${context}" -n pricing get gateway pricing-waypoint \
        -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}' 2>/dev/null || true
    )"
    svc_name="$(pricing_waypoint_service_name "${cluster}")"

    if [[ "${programmed}" == "True" ]] && kubectl --context "${context}" -n pricing get service "${svc_name}" \
      >/dev/null 2>&1; then
      kubectl --context "${context}" -n pricing label service "${svc_name}" \
        istio.io/global=true --overwrite >/dev/null
      kubectl --context "${context}" -n pricing rollout status deployment \
        -l gateway.networking.k8s.io/gateway-name=pricing-waypoint \
        --timeout=180s >/dev/null
      kubectl --context "${context}" -n pricing annotate gateway pricing-waypoint \
        mesh-loop.dev/reconcile-at- >/dev/null 2>&1 || true
      pass "${cluster} pricing waypoint is Programmed and global"
      return 0
    fi

    sleep 2
  done

  kubectl --context "${context}" -n pricing get gateway,svc,deploy,pod || true
  fail "${cluster} pricing waypoint did not become ready"
}

wait_for_pricing_backends() {
  local cluster="$1"
  local context="kind-${cluster}"
  local service

  for service in pricing pricing-east pricing-west; do
    if ! kubectl --context "${context}" -n pricing get service "${service}" >/dev/null 2>&1; then
      fail "${cluster}/pricing Service ${service} is missing"
    fi
  done

  pass "${cluster} pricing services are present"
}

render_shift_manifest() {
  local output="$1"

  cat >"${output}" <<YAML
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: pricing-shift
  namespace: pricing
  labels:
    app.kubernetes.io/part-of: mesh-loop
    mesh-loop.dev/phase: "10"
  annotations:
    mesh-loop.dev/east-weight: "${EAST_WEIGHT}"
    mesh-loop.dev/west-weight: "${WEST_WEIGHT}"
spec:
  parentRefs:
    - group: ""
      kind: Service
      name: pricing
      port: 8080
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      backendRefs:
        - group: ""
          kind: Service
          name: pricing-east
          port: 8080
          weight: ${EAST_WEIGHT}
        - group: ""
          kind: Service
          name: pricing-west
          port: 8080
          weight: ${WEST_WEIGHT}
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: pricing-traffic-shift
  namespace: pricing
  labels:
    app.kubernetes.io/part-of: mesh-loop
    mesh-loop.dev/phase: "10"
data:
  eastWeight: "${EAST_WEIGHT}"
  westWeight: "${WEST_WEIGHT}"
  backends: "pricing-east=${EAST_WEIGHT},pricing-west=${WEST_WEIGHT}"
  note: "Waypoint-backed traffic-shift preset generated by make demo-shift-* and reconciled by Argo CD."
YAML
}

content_sha() {
  local path="$1"
  local response

  if response="$(gitea_api GET "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${path}?ref=main" 2>/dev/null)"; then
    node -e 'const body = JSON.parse(process.argv[1]); process.stdout.write(body.sha || "");' "${response}"
  fi
}

commit_manifest() {
  local path="$1"
  local file="$2"
  local sha
  local method
  local payload

  sha="$(content_sha "${path}")"
  if [[ -n "${sha}" ]]; then
    method="PUT"
  else
    method="POST"
  fi

  payload="$(
    node -e '
      const fs = require("fs");
      const file = process.argv[1];
      const message = process.argv[2];
      const sha = process.argv[3];
      const payload = {
        branch: "main",
        message,
        content: fs.readFileSync(file).toString("base64"),
      };
      if (sha) payload.sha = sha;
      process.stdout.write(JSON.stringify(payload));
    ' "${file}" "phase-10: set pricing traffic shift ${EAST_WEIGHT}/${WEST_WEIGHT}" "${sha}"
  )"

  gitea_api "${method}" "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${path}" "${payload}" >/dev/null
  pass "committed ${path} to runtime Git"
}

refresh_policy_app() {
  local cluster="$1"
  local app="mesh-policy-${cluster}-pricing"

  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" annotate application "${app}" \
    argocd.argoproj.io/refresh=hard --overwrite >/dev/null
}

route_conditions_ready() {
  local json="$1"

  node -e '
    const body = JSON.parse(process.argv[1]);
    const parents = body.status?.parents || [];
    const conditions = parents.flatMap((parent) => parent.conditions || []);
    const has = (type) => conditions.some((condition) => condition.type === type && condition.status === "True");
    process.exit(has("Accepted") && has("ResolvedRefs") ? 0 : 1);
  ' "${json}"
}

wait_for_shift() {
  local cluster="$1"
  local expected_east="$2"
  local expected_west="$3"
  local east_value
  local west_value
  local route_json

  for _ in {1..90}; do
    east_value="$(
      kubectl --context "kind-${cluster}" -n pricing get configmap pricing-traffic-shift \
        -o jsonpath='{.data.eastWeight}' 2>/dev/null || true
    )"
    west_value="$(
      kubectl --context "kind-${cluster}" -n pricing get configmap pricing-traffic-shift \
        -o jsonpath='{.data.westWeight}' 2>/dev/null || true
    )"
    route_json="$(
      kubectl --context "kind-${cluster}" -n pricing get httproute pricing-shift \
        -o json 2>/dev/null || true
    )"
    if [[ "${east_value}" == "${expected_east}" && "${west_value}" == "${expected_west}" ]] &&
      [[ -n "${route_json}" ]] &&
      route_conditions_ready "${route_json}" 2>/dev/null; then
      pass "${cluster} pricing HTTPRoute is accepted at ${expected_east}/${expected_west}"
      return 0
    fi
    sleep 2
  done

  kubectl --context "kind-${cluster}" -n pricing describe httproute pricing-shift || true
  fail "${cluster} pricing traffic-shift preset did not reconcile"
}

ensure_checkout_grant() {
  local cluster="$1"

  if kubectl --context "kind-${cluster}" -n pricing get authorizationpolicy from-checkout \
    >/dev/null 2>&1 &&
    kubectl --context "kind-${cluster}" -n pricing get authorizationpolicy from-checkout-ztunnel \
      >/dev/null 2>&1; then
    pass "checkout to pricing in ${cluster} is approved"
    return 0
  fi

  fail "checkout to pricing in ${cluster} is not approved; run Scene 5 or make demo-failover before measuring Scene 6 traffic"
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

run_sample_loop() {
  local success=0
  local failure=0
  local east_hits=0
  local west_hits=0
  local other_hits=0
  local response
  local cluster

  printf 'INFO issuing %s calls to %s after %s/%s shift\n' \
    "${SHIFT_SAMPLE_CALLS}" "${PRICING_URL}" "${EAST_WEIGHT}" "${WEST_WEIGHT}"
  for i in $(seq 1 "${SHIFT_SAMPLE_CALLS}"); do
    if response="$(curl_pricing 2>&1)" && [[ "${response}" == *'"app":"pricing"'* ]]; then
      success=$((success + 1))
      cluster="$(printf '%s' "${response}" | extract_cluster 2>/dev/null || true)"
      case "${cluster}" in
        east) east_hits=$((east_hits + 1)) ;;
        west) west_hits=$((west_hits + 1)) ;;
        *) other_hits=$((other_hits + 1)) ;;
      esac
    else
      failure=$((failure + 1))
      printf 'CALL %03d FAIL %s\n' "${i}" "${response//$'\n'/ }"
    fi
  done

  LOOP_SUCCESS="${success}"
  LOOP_FAILURE="${failure}"
  LOOP_EAST_HITS="${east_hits}"
  LOOP_WEST_HITS="${west_hits}"
  LOOP_OTHER_HITS="${other_hits}"

  printf 'INFO traffic-shift result: success=%s failure=%s east=%s west=%s other=%s\n' \
    "${success}" "${failure}" "${east_hits}" "${west_hits}" "${other_hits}"
  log "$(printf 'traffic-shift %s/%s result: %d calls — east: %d, west: %d, other: %d, failures: %d' \
    "${EAST_WEIGHT}" \
    "${WEST_WEIGHT}" \
    "${SHIFT_SAMPLE_CALLS}" \
    "${east_hits}" \
    "${west_hits}" \
    "${other_hits}" \
    "${failure}")"
}

absolute_value() {
  local value="$1"

  if (( value < 0 )); then
    printf '%s\n' "$((-value))"
  else
    printf '%s\n' "${value}"
  fi
}

validate_distribution() {
  local east_basis_points
  local expected_basis_points
  local delta

  if [[ "${LOOP_FAILURE}" -gt 0 || "${LOOP_OTHER_HITS}" -gt 0 ]]; then
    fail "traffic sample had failures=${LOOP_FAILURE} other=${LOOP_OTHER_HITS}"
  fi
  if [[ "${LOOP_SUCCESS}" -lt 1 ]]; then
    fail "traffic sample had no successful pricing responses"
  fi
  if [[ "${EAST_WEIGHT}" -eq 0 && "${LOOP_EAST_HITS}" -ne 0 ]]; then
    fail "expected no east responses for 0/${WEST_WEIGHT}, got ${LOOP_EAST_HITS}"
  fi
  if [[ "${WEST_WEIGHT}" -eq 0 && "${LOOP_WEST_HITS}" -ne 0 ]]; then
    fail "expected no west responses for ${EAST_WEIGHT}/0, got ${LOOP_WEST_HITS}"
  fi
  if [[ "${EAST_WEIGHT}" -gt 0 && "${LOOP_EAST_HITS}" -lt 1 ]]; then
    fail "expected at least one east response for ${EAST_WEIGHT}/${WEST_WEIGHT}"
  fi
  if [[ "${WEST_WEIGHT}" -gt 0 && "${LOOP_WEST_HITS}" -lt 1 ]]; then
    fail "expected at least one west response for ${EAST_WEIGHT}/${WEST_WEIGHT}"
  fi

  east_basis_points=$((LOOP_EAST_HITS * 10000 / LOOP_SUCCESS))
  expected_basis_points=$((EAST_WEIGHT * 100))
  delta="$(absolute_value "$((east_basis_points - expected_basis_points))")"
  if (( delta > SHIFT_TOLERANCE_BASIS_POINTS )); then
    fail "observed east share $((east_basis_points / 100)).$((east_basis_points % 100))% outside tolerance for ${EAST_WEIGHT}/${WEST_WEIGHT}"
  fi

  pass "observed traffic matches ${EAST_WEIGHT}/${WEST_WEIGHT} within tolerance"
}

trap cleanup EXIT

validate_weights
ensure_platform
wait_for_app_sync app-east-checkout
wait_for_app_sync app-east-pricing
wait_for_app_sync app-west-pricing
wait_for_pricing_ready east
wait_for_pricing_ready west
wait_for_pricing_backends east
wait_for_pricing_backends west
wait_for_pricing_waypoint east
wait_for_pricing_waypoint west
ensure_checkout_grant east
ensure_checkout_grant west
ensure_curl_pod
start_runtime_git_port_forward

east_manifest="$(mktemp -t mesh-loop-phase10-shift-east.XXXXXX.yaml)"
west_manifest="$(mktemp -t mesh-loop-phase10-shift-west.XXXXXX.yaml)"
render_shift_manifest "${east_manifest}"
render_shift_manifest "${west_manifest}"

commit_manifest "mesh-policies/east/pricing/${SHIFT_FILE}" "${east_manifest}"
commit_manifest "mesh-policies/west/pricing/${SHIFT_FILE}" "${west_manifest}"
refresh_policy_app east
refresh_policy_app west
wait_for_shift east "${EAST_WEIGHT}" "${WEST_WEIGHT}"
wait_for_shift west "${EAST_WEIGHT}" "${WEST_WEIGHT}"
sleep "${SHIFT_ROUTE_SETTLE_SECONDS}"
run_sample_loop
validate_distribution

pass "pricing traffic-shift preset ${EAST_WEIGHT}/${WEST_WEIGHT} is reconciled and enforced"
