#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl
require_cmd curl

CURL_POD="${CURL_POD:-mesh-loop-smoke-curl}"

pass() {
  printf 'PASS %s\n' "$*"
}

fail() {
  printf 'FAIL %s\n' "$*" >&2
  exit 1
}

cleanup() {
  kubectl --context kind-mgmt delete pod "${CURL_POD}" \
    --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
}

wait_for_app() {
  local app="$1"
  local sync_status=""
  local health_status=""

  for _ in {1..90}; do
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

assert_cluster() {
  local cluster="$1"

  kind_cluster_exists "${cluster}" || fail "kind cluster ${cluster} is missing"
  kubectl --context "$(kind_context "${cluster}")" get nodes >/dev/null
  pass "cluster ${cluster} is reachable"
}

assert_ambient_namespace() {
  local cluster="$1"
  local namespace="$2"
  local label

  label="$(
    kubectl --context "kind-${cluster}" get namespace "${namespace}" \
      -o jsonpath='{.metadata.labels.istio\.io/dataplane-mode}' 2>/dev/null || true
  )"
  [[ "${label}" == "ambient" ]] ||
    fail "namespace ${cluster}/${namespace} is not ambient-labeled"
  pass "namespace ${cluster}/${namespace} is ambient-labeled"
}

assert_no_sidecars() {
  local cluster="$1"
  local namespace="$2"

  if kubectl --context "kind-${cluster}" -n "${namespace}" get pods \
    -o go-template='{{range .items}}{{if index .metadata.annotations "sidecar.istio.io/status"}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' |
    grep -q .; then
    fail "sidecar-injected pod found in ${cluster}/${namespace}"
  fi
  pass "namespace ${cluster}/${namespace} has no sidecars"
}

assert_pricing_waypoint() {
  local cluster="$1"
  local programmed
  local gateway_class
  local svc
  local waypoint_svc
  local use_waypoint
  local global_label

  gateway_class="$(
    kubectl --context "kind-${cluster}" -n pricing get gateway pricing-waypoint \
      -o jsonpath='{.spec.gatewayClassName}' 2>/dev/null || true
  )"
  [[ "${gateway_class}" == "istio-waypoint" ]] ||
    fail "${cluster}/pricing-waypoint has gatewayClassName=${gateway_class:-unset}"

  programmed="$(
    kubectl --context "kind-${cluster}" -n pricing get gateway pricing-waypoint \
      -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}' 2>/dev/null || true
  )"
  [[ "${programmed}" == "True" ]] ||
    fail "${cluster}/pricing-waypoint is not Programmed"

  for svc in pricing pricing-east pricing-west; do
    use_waypoint="$(
      kubectl --context "kind-${cluster}" -n pricing get service "${svc}" \
        -o jsonpath='{.metadata.labels.istio\.io/use-waypoint}' 2>/dev/null || true
    )"
    [[ "${use_waypoint}" == "pricing-waypoint" ]] ||
      fail "${cluster}/pricing Service ${svc} is not enrolled to pricing-waypoint"
  done

  waypoint_svc="$(
    kubectl --context "kind-${cluster}" -n pricing get service \
      -l gateway.networking.k8s.io/gateway-name=pricing-waypoint \
      -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true
  )"
  [[ -n "${waypoint_svc}" ]] || fail "${cluster}/pricing waypoint Service is missing"
  global_label="$(
    kubectl --context "kind-${cluster}" -n pricing get service "${waypoint_svc}" \
      -o jsonpath='{.metadata.labels.istio\.io/global}' 2>/dev/null || true
  )"
  [[ "${global_label}" == "true" ]] ||
    fail "${cluster}/pricing waypoint Service ${waypoint_svc} is not global"

  pass "${cluster}/pricing waypoint is ready and services are enrolled"
}

wait_for_checkout_ip() {
  local ip=""

  for _ in {1..90}; do
    ip="$(
      kubectl --context kind-east -n checkout get service checkout \
        -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true
    )"
    if [[ -n "${ip}" ]]; then
      printf '%s\n' "${ip}"
      return 0
    fi
    sleep 2
  done

  return 1
}

curl_from_mgmt() {
  local url="$1"

  kubectl --context kind-mgmt exec "${CURL_POD}" -- curl -fsS --max-time 5 "${url}"
}

trap cleanup EXIT

for cluster in mgmt east west; do
  assert_cluster "${cluster}"
done

for app in \
  mesh-loop-root \
  app-east-checkout \
  app-east-pricing \
  app-west-pricing \
  mesh-policy-east-pricing \
  mesh-policy-west-pricing \
  portal-api \
  portal-web; do
  wait_for_app "${app}"
done

for cluster in east west; do
  assert_ambient_namespace "${cluster}" pricing
  assert_no_sidecars "${cluster}" pricing
  assert_pricing_waypoint "${cluster}"
done
assert_ambient_namespace east checkout
assert_no_sidecars east checkout

checkout_ip="$(wait_for_checkout_ip)" ||
  fail "checkout LoadBalancer IP was not assigned"
pass "checkout LoadBalancer IP is ${checkout_ip}"

kubectl --context kind-mgmt delete pod "${CURL_POD}" \
  --ignore-not-found=true --wait=true >/dev/null
kubectl --context kind-mgmt run "${CURL_POD}" \
  --image=curlimages/curl:8.16.0 \
  --restart=Never \
  --command -- sleep 3600 >/dev/null
kubectl --context kind-mgmt wait --for=condition=Ready "pod/${CURL_POD}" \
  --timeout=180s >/dev/null

curl_from_mgmt "http://${checkout_ip}:8080/whoami" >/tmp/mesh-loop-smoke-checkout.json
grep -q '"app":"checkout"' /tmp/mesh-loop-smoke-checkout.json ||
  fail "checkout /whoami did not identify checkout"
grep -q '"cluster":"east"' /tmp/mesh-loop-smoke-checkout.json ||
  fail "checkout /whoami did not identify east"
pass "checkout /whoami is reachable"

for entry in \
  "portal.mesh.local /" \
  "argocd.mesh.local /" \
  "kiali.mesh.local /kiali/" \
  "grafana.mesh.local /login"; do
  host="${entry%% *}"
  path="${entry#* }"
  if ! curl -fsSL --max-time 5 -H "Host: ${host}" "http://127.0.0.1${path}" >/dev/null; then
    fail "demo URL ${host}${path} is not reachable"
  fi
done
pass "demo URLs are reachable through management ingress"

pass "mesh-loop smoke acceptance"
