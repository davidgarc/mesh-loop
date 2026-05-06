#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl
require_cmd curl

CURL_POD="phase06-curl"

cleanup() {
  kubectl --context kind-mgmt delete pod "${CURL_POD}" --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
  if [[ -n "${kiali_pf_pid:-}" ]]; then
    kill "${kiali_pf_pid}" >/dev/null 2>&1 || true
  fi
}

wait_for_app() {
  local app="$1"
  local sync_status=""
  local health_status=""

  for _ in {1..240}; do
    sync_status="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" -o jsonpath='{.status.sync.status}' 2>/dev/null || true)"
    health_status="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" -o jsonpath='{.status.health.status}' 2>/dev/null || true)"
    if [[ "${sync_status}" == "Synced" && "${health_status}" == "Healthy" ]]; then
      printf 'PASS Argo CD app %s is Synced and Healthy\n' "${app}"
      return 0
    fi
    sleep 5
  done

  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" describe application "${app}" || true
  printf 'FAIL Argo CD app %s sync=%s health=%s\n' "${app}" "${sync_status:-unset}" "${health_status:-unset}" >&2
  return 1
}

wait_for_http() {
  local url="$1"
  for _ in {1..60}; do
    if curl -kfsS "${url}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  return 1
}

wait_for_lb_ip() {
  local ip=""

  for _ in {1..120}; do
    ip="$(kubectl --context kind-east -n checkout get service checkout -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
    if [[ -n "${ip}" ]]; then
      printf '%s\n' "${ip}"
      return 0
    fi
    sleep 2
  done

  kubectl --context kind-east -n checkout get service checkout || true
  return 1
}

assert_ambient_namespace() {
  local cluster="$1"
  local namespace="$2"
  local label

  label="$(kubectl --context "kind-${cluster}" get namespace "${namespace}" -o jsonpath='{.metadata.labels.istio\.io/dataplane-mode}')"
  if [[ "${label}" != "ambient" ]]; then
    printf 'FAIL namespace %s on %s has dataplane label %s\n' "${namespace}" "${cluster}" "${label:-unset}" >&2
    exit 1
  fi
  printf 'PASS namespace %s on %s is ambient-labeled\n' "${namespace}" "${cluster}"
}

assert_no_sidecar() {
  local cluster="$1"
  local namespace="$2"

  if kubectl --context "kind-${cluster}" -n "${namespace}" get pods \
    -o go-template='{{range .items}}{{if index .metadata.annotations "sidecar.istio.io/status"}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' \
    | grep -q .; then
    printf 'FAIL sidecar injection annotation found in %s/%s\n' "${cluster}" "${namespace}" >&2
    exit 1
  fi
  printf 'PASS namespace %s on %s has no sidecar-injected pods\n' "${namespace}" "${cluster}"
}

curl_from_mgmt() {
  local url="$1"
  kubectl --context kind-mgmt exec "${CURL_POD}" -- curl -fsS "${url}"
}

assert_kiali_workload() {
  local cluster="$1"
  local workload="$2"
  local namespaces="$3"
  local response="/tmp/mesh-loop-phase06-kiali-${cluster}.json"

  for _ in {1..60}; do
    if curl -fsS "http://127.0.0.1:20001/kiali/api/clusters/workloads?clusterName=${cluster}&namespaces=${namespaces}&health=false&istioResources=false" >"${response}" 2>/tmp/mesh-loop-phase06-kiali.err; then
      if grep -q "\"name\":\"${workload}\"" "${response}"; then
        printf 'PASS Kiali sees workload %s on %s\n' "${workload}" "${cluster}"
        return 0
      fi
    fi
    sleep 5
  done

  cat /tmp/mesh-loop-phase06-kiali.err >&2 || true
  cat "${response}" >&2 || true
  printf 'FAIL Kiali did not report workload %s on %s\n' "${workload}" "${cluster}" >&2
  exit 1
}

assert_pricing_waypoint() {
  local cluster="$1"
  local gateway_class
  local programmed
  local svc
  local waypoint_svc
  local use_waypoint
  local global_label

  gateway_class="$(
    kubectl --context "kind-${cluster}" -n pricing get gateway pricing-waypoint \
      -o jsonpath='{.spec.gatewayClassName}' 2>/dev/null || true
  )"
  if [[ "${gateway_class}" != "istio-waypoint" ]]; then
    printf 'FAIL %s pricing-waypoint gatewayClassName=%s\n' \
      "${cluster}" "${gateway_class:-unset}" >&2
    exit 1
  fi

  programmed="$(
    kubectl --context "kind-${cluster}" -n pricing get gateway pricing-waypoint \
      -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}' 2>/dev/null || true
  )"
  if [[ "${programmed}" != "True" ]]; then
    printf 'FAIL %s pricing-waypoint Programmed=%s\n' \
      "${cluster}" "${programmed:-unset}" >&2
    exit 1
  fi

  for svc in pricing pricing-east pricing-west; do
    use_waypoint="$(
      kubectl --context "kind-${cluster}" -n pricing get service "${svc}" \
        -o jsonpath='{.metadata.labels.istio\.io/use-waypoint}' 2>/dev/null || true
    )"
    if [[ "${use_waypoint}" != "pricing-waypoint" ]]; then
      printf 'FAIL %s pricing Service %s use-waypoint=%s\n' \
        "${cluster}" "${svc}" "${use_waypoint:-unset}" >&2
      exit 1
    fi
  done

  waypoint_svc="$(
    kubectl --context "kind-${cluster}" -n pricing get service \
      -l gateway.networking.k8s.io/gateway-name=pricing-waypoint \
      -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true
  )"
  if [[ -z "${waypoint_svc}" ]]; then
    printf 'FAIL %s pricing waypoint Service is missing\n' "${cluster}" >&2
    exit 1
  fi

  global_label="$(
    kubectl --context "kind-${cluster}" -n pricing get service "${waypoint_svc}" \
      -o jsonpath='{.metadata.labels.istio\.io/global}' 2>/dev/null || true
  )"
  if [[ "${global_label}" != "true" ]]; then
    printf 'FAIL %s pricing waypoint Service %s global=%s\n' \
      "${cluster}" "${waypoint_svc}" "${global_label:-unset}" >&2
    exit 1
  fi

  printf 'PASS pricing waypoint is Programmed and service-enrolled on %s\n' "${cluster}"
}

trap cleanup EXIT

make up

for app in \
  app-east-checkout \
  app-east-pricing \
  app-east-inventory \
  app-west-pricing \
  app-west-inventory; do
  wait_for_app "${app}"
done

for cluster in east west; do
  for namespace in pricing inventory; do
    kubectl --context "kind-${cluster}" -n "${namespace}" rollout status "deployment/${namespace}" --timeout=180s
    assert_ambient_namespace "${cluster}" "${namespace}"
    assert_no_sidecar "${cluster}" "${namespace}"
  done
  assert_pricing_waypoint "${cluster}"
done

kubectl --context kind-east -n checkout rollout status deployment/checkout --timeout=180s
assert_ambient_namespace east checkout
assert_no_sidecar east checkout

if kubectl --context kind-west -n checkout get deployment checkout >/dev/null 2>&1; then
  printf 'FAIL checkout workload unexpectedly exists on west\n' >&2
  exit 1
fi
printf 'PASS checkout is deployed only on east\n'

checkout_ip="$(wait_for_lb_ip)"
printf 'PASS checkout LoadBalancer IP is %s\n' "${checkout_ip}"

kubectl --context kind-mgmt delete pod "${CURL_POD}" --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
kubectl --context kind-mgmt run "${CURL_POD}" --image=curlimages/curl:8.16.0 --restart=Never --command -- sleep 3600 >/dev/null
kubectl --context kind-mgmt wait --for=condition=Ready "pod/${CURL_POD}" --timeout=180s >/dev/null

curl_from_mgmt "http://${checkout_ip}:8080/whoami" >/tmp/mesh-loop-phase06-checkout-whoami.json
grep -q '"app":"checkout"' /tmp/mesh-loop-phase06-checkout-whoami.json
grep -q '"cluster":"east"' /tmp/mesh-loop-phase06-checkout-whoami.json
printf 'PASS checkout /whoami is reachable via MetalLB IP\n'

curl_from_mgmt "http://${checkout_ip}:8080/checkout" >/tmp/mesh-loop-phase06-checkout-call.json
grep -q '"pricing"' /tmp/mesh-loop-phase06-checkout-call.json
grep -q '"inventory"' /tmp/mesh-loop-phase06-checkout-call.json
printf 'PASS checkout can call pricing and inventory sample services\n'

kiali_pf_log="$(mktemp -t mesh-loop-phase06-kiali-pf.XXXXXX.log)"
kubectl --context kind-east -n istio-system port-forward svc/kiali 20001:20001 >"${kiali_pf_log}" 2>&1 &
kiali_pf_pid="$!"

if ! wait_for_http "http://127.0.0.1:20001/kiali/"; then
  cat "${kiali_pf_log}" >&2 || true
  printf 'FAIL Kiali was not reachable through port-forward\n' >&2
  exit 1
fi

assert_kiali_workload east checkout checkout,pricing,inventory
assert_kiali_workload east pricing checkout,pricing,inventory
assert_kiali_workload east inventory checkout,pricing,inventory
assert_kiali_workload west pricing pricing,inventory
assert_kiali_workload west inventory pricing,inventory

printf 'PASS phase06 sample-app GitOps acceptance\n'
