#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl
require_cmd curl

EAST_NS="phase05-client"
WEST_NS="phase05-west"
WEST_SERVICE="west-only"

cleanup() {
  kubectl --context kind-east delete namespace "${EAST_NS}" --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
  kubectl --context kind-east delete namespace "${WEST_NS}" --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
  kubectl --context kind-west delete namespace "${WEST_NS}" --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
  if [[ -n "${kiali_pf_pid:-}" ]]; then
    kill "${kiali_pf_pid}" >/dev/null 2>&1 || true
  fi
  if [[ -n "${ztunnel_pf_pid:-}" ]]; then
    kill "${ztunnel_pf_pid}" >/dev/null 2>&1 || true
  fi
  if [[ -n "${prometheus_pf_pid:-}" ]]; then
    kill "${prometheus_pf_pid}" >/dev/null 2>&1 || true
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

gateway_service_name() {
  local cluster="$1"
  local svc_name

  svc_name="$(kubectl --context "kind-${cluster}" -n istio-system get service \
    -l gateway.networking.k8s.io/gateway-name=istio-eastwestgateway \
    -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  if [[ -z "${svc_name}" ]]; then
    svc_name="istio-eastwestgateway"
  fi
  printf '%s\n' "${svc_name}"
}

wait_for_gateway_ip() {
  local cluster="$1"
  local svc_name
  local ip=""

  for _ in {1..120}; do
    svc_name="$(gateway_service_name "${cluster}")"
    ip="$(kubectl --context "kind-${cluster}" -n istio-system get service "${svc_name}" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
    if [[ -n "${ip}" ]]; then
      printf 'PASS %s east-west gateway %s has external IP %s\n' "${cluster}" "${svc_name}" "${ip}"
      return 0
    fi
    sleep 2
  done

  kubectl --context "kind-${cluster}" -n istio-system get gateway,svc,pod || true
  printf 'FAIL %s east-west gateway did not get an external IP\n' "${cluster}" >&2
  return 1
}

trap cleanup EXIT

make up

for cluster in east west; do
  for app in \
    "platform-${cluster}" \
    "${cluster}-istio-system-namespace" \
    "${cluster}-cert-manager" \
    "${cluster}-istio-cacerts" \
    "${cluster}-gateway-api-crds" \
    "${cluster}-istio-base" \
    "${cluster}-istiod" \
    "${cluster}-remote-secrets" \
    "${cluster}-istio-cni" \
    "${cluster}-ztunnel" \
    "${cluster}-eastwest-gateway" \
    "${cluster}-kube-prometheus-stack" \
    "${cluster}-istio-podmonitors" \
    "${cluster}-kiali"; do
    wait_for_app "${app}"
  done
done

for cluster in east west; do
  kubectl --context "kind-${cluster}" -n istio-system rollout status deployment/istiod --timeout=180s
  kubectl --context "kind-${cluster}" -n istio-system rollout status daemonset/istio-cni-node --timeout=180s
  kubectl --context "kind-${cluster}" -n istio-system rollout status daemonset/ztunnel --timeout=180s
  wait_for_gateway_ip "${cluster}"

  if kubectl --context "kind-${cluster}" -n istio-system get pods \
    -o go-template='{{range .items}}{{if index .metadata.annotations "sidecar.istio.io/status"}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' \
    | grep -q .; then
    printf 'FAIL sidecar container detected in %s istio-system\n' "${cluster}" >&2
    exit 1
  fi
  printf 'PASS %s ambient control plane has no injected sidecars\n' "${cluster}"
done

kubectl --context kind-east -n istio-system get secret -l istio/multiCluster=true -o jsonpath='{.items[*].metadata.name}' | grep -qw 'istio-remote-secret-west'
kubectl --context kind-west -n istio-system get secret -l istio/multiCluster=true -o jsonpath='{.items[*].metadata.name}' | grep -qw 'istio-remote-secret-east'
kubectl --context kind-east -n istio-system get secret -l kiali.io/multiCluster=true -o jsonpath='{.items[*].metadata.name}' | grep -qw 'kiali-remote-secret-west'
kubectl --context kind-east -n istio-system get secret kiali-multi-cluster-secret -o jsonpath='{.data.west}' | grep -q .
kubectl --context kind-west -n istio-system get secret kiali-multi-cluster-secret -o jsonpath='{.data.east}' | grep -q .
printf 'PASS Istio and Kiali remote cluster secrets are present\n'

kubectl --context kind-east create namespace "${EAST_NS}" --dry-run=client -o yaml \
  | kubectl --context kind-east apply -f -
kubectl --context kind-east label namespace "${EAST_NS}" istio.io/dataplane-mode=ambient --overwrite

kubectl --context kind-west create namespace "${WEST_NS}" --dry-run=client -o yaml \
  | kubectl --context kind-west apply -f -
kubectl --context kind-west label namespace "${WEST_NS}" istio.io/dataplane-mode=ambient --overwrite

kubectl --context kind-east create namespace "${WEST_NS}" --dry-run=client -o yaml \
  | kubectl --context kind-east apply -f -
kubectl --context kind-east label namespace "${WEST_NS}" istio.io/dataplane-mode=ambient --overwrite

kubectl --context kind-west -n "${WEST_NS}" apply -f - <<YAML
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${WEST_SERVICE}
  labels:
    app: ${WEST_SERVICE}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: ${WEST_SERVICE}
  template:
    metadata:
      labels:
        app: ${WEST_SERVICE}
    spec:
      nodeSelector:
        kubernetes.io/hostname: west-worker
      containers:
        - name: nginx
          image: nginx:1.29.3-alpine
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: ${WEST_SERVICE}
  labels:
    istio.io/global: "true"
spec:
  selector:
    app: ${WEST_SERVICE}
  ports:
    - name: http
      port: 80
      targetPort: 80
YAML

kubectl --context kind-east -n "${WEST_NS}" apply -f - <<YAML
apiVersion: v1
kind: Service
metadata:
  name: ${WEST_SERVICE}
  labels:
    istio.io/global: "true"
    mesh-loop.dev/dns-stub: "true"
spec:
  selector:
    app: ${WEST_SERVICE}
  ports:
    - name: http
      port: 80
      targetPort: 80
YAML

kubectl --context kind-east -n "${EAST_NS}" apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: curl
  labels:
    app: curl
spec:
  replicas: 1
  selector:
    matchLabels:
      app: curl
  template:
    metadata:
      labels:
        app: curl
    spec:
      nodeSelector:
        kubernetes.io/hostname: east-worker
      containers:
        - name: curl
          image: curlimages/curl:8.16.0
          command:
            - sleep
            - "3600"
YAML

kubectl --context kind-west -n "${WEST_NS}" rollout status "deployment/${WEST_SERVICE}" --timeout=180s
kubectl --context kind-east -n "${EAST_NS}" rollout status deployment/curl --timeout=180s

east_endpoint_ips="$(kubectl --context kind-east -n "${WEST_NS}" get endpoints "${WEST_SERVICE}" -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null || true)"
if [[ -n "${east_endpoint_ips}" ]]; then
  printf 'FAIL %s has unexpected east endpoints: %s\n' "${WEST_SERVICE}" "${east_endpoint_ips}" >&2
  exit 1
fi
if kubectl --context kind-east -n "${WEST_NS}" get pods -l "app=${WEST_SERVICE}" -o jsonpath='{.items[*].metadata.name}' | grep -q .; then
  printf 'FAIL %s workload unexpectedly exists on east\n' "${WEST_SERVICE}" >&2
  exit 1
fi
printf 'PASS %s backing workload exists only on west; east has DNS-only service stub\n' "${WEST_SERVICE}"

curl_pod="$(kubectl --context kind-east -n "${EAST_NS}" get pod -l app=curl -o jsonpath='{.items[0].metadata.name}')"
west_host="${WEST_SERVICE}.${WEST_NS}.svc.cluster.local"

for _ in {1..30}; do
  if kubectl --context kind-east -n "${EAST_NS}" exec "${curl_pod}" -- curl -fsS "http://${west_host}/" >/dev/null; then
    break
  fi
  sleep 2
done

kubectl --context kind-east -n "${EAST_NS}" exec "${curl_pod}" -- curl -fsS "http://${west_host}/" >/dev/null
for _ in {1..10}; do
  kubectl --context kind-east -n "${EAST_NS}" exec "${curl_pod}" -- curl -fsS "http://${west_host}/" >/dev/null
done
printf 'PASS east client reached west-only service via %s\n' "${west_host}"

if kubectl --context kind-east -n "${EAST_NS}" get pods -o jsonpath='{range .items[*]}{.spec.containers[*].name}{"\n"}{end}' | grep -q 'istio-proxy'; then
  printf 'FAIL sidecar container detected in east Phase 5 client namespace\n' >&2
  exit 1
fi
if kubectl --context kind-west -n "${WEST_NS}" get pods -o jsonpath='{range .items[*]}{.spec.containers[*].name}{"\n"}{end}' | grep -q 'istio-proxy'; then
  printf 'FAIL sidecar container detected in west Phase 5 service namespace\n' >&2
  exit 1
fi
printf 'PASS Phase 5 test workloads ran without sidecars\n'

ztunnel_pod="$(kubectl --context kind-east -n istio-system get pod -l app=ztunnel --field-selector spec.nodeName=east-worker -o jsonpath='{.items[0].metadata.name}')"
ztunnel_pf_log="$(mktemp -t mesh-loop-phase05-ztunnel-pf.XXXXXX.log)"
kubectl --context kind-east -n istio-system port-forward "pod/${ztunnel_pod}" 15020:15020 >"${ztunnel_pf_log}" 2>&1 &
ztunnel_pf_pid="$!"

for _ in {1..60}; do
  if curl -fsS http://127.0.0.1:15020/stats/prometheus >/tmp/mesh-loop-phase05-ztunnel-metrics.txt 2>/dev/null; then
    break
  fi
  if curl -fsS http://127.0.0.1:15020/metrics >/tmp/mesh-loop-phase05-ztunnel-metrics.txt 2>/dev/null; then
    break
  fi
  sleep 2
done

if ! grep 'istio_tcp_connections_opened_total' /tmp/mesh-loop-phase05-ztunnel-metrics.txt \
  | grep "destination_service=\"${west_host}\"" \
  | grep 'destination_cluster="west"' \
  | grep 'connection_security_policy="mutual_tls"' >/dev/null; then
  cat "${ztunnel_pf_log}" >&2 || true
  grep 'istio_tcp_connections_opened_total' /tmp/mesh-loop-phase05-ztunnel-metrics.txt >&2 || true
  printf 'FAIL did not find east-to-west mutual_tls ztunnel metric\n' >&2
  exit 1
fi
printf 'PASS ztunnel reported mutual_tls traffic from east to west\n'

prometheus_pf_log="$(mktemp -t mesh-loop-phase05-prometheus-pf.XXXXXX.log)"
kubectl --context kind-east -n observability port-forward svc/kube-prometheus-stack-prometheus 19090:9090 >"${prometheus_pf_log}" 2>&1 &
prometheus_pf_pid="$!"

if ! wait_for_http "http://127.0.0.1:19090/-/ready"; then
  cat "${prometheus_pf_log}" >&2 || true
  printf 'FAIL Prometheus was not reachable through port-forward\n' >&2
  exit 1
fi

prometheus_query='sum(rate(istio_tcp_received_bytes_total{reporter="source",source_workload_namespace="'${EAST_NS}'",destination_workload_namespace="'${WEST_NS}'",destination_cluster="west"}[600s])) by (source_cluster,destination_cluster,destination_workload,destination_service)'
for _ in {1..60}; do
  kubectl --context kind-east -n "${EAST_NS}" exec "${curl_pod}" -- curl -fsS "http://${west_host}/" >/dev/null || true
  if curl -G -fsS "http://127.0.0.1:19090/api/v1/query" \
    --data-urlencode "query=${prometheus_query}" \
    >/tmp/mesh-loop-phase05-prometheus-query.json 2>/tmp/mesh-loop-phase05-prometheus-query.err; then
    if grep -q '"destination_cluster":"west"' /tmp/mesh-loop-phase05-prometheus-query.json \
      && ! grep -q '"result":\[\]' /tmp/mesh-loop-phase05-prometheus-query.json; then
      printf 'PASS Prometheus scraped east-to-west ztunnel TCP rate for Kiali\n'
      break
    fi
  fi
  sleep 5
done

if ! grep -q '"destination_cluster":"west"' /tmp/mesh-loop-phase05-prometheus-query.json \
  || grep -q '"result":\[\]' /tmp/mesh-loop-phase05-prometheus-query.json; then
  cat /tmp/mesh-loop-phase05-prometheus-query.err >&2 || true
  cat /tmp/mesh-loop-phase05-prometheus-query.json >&2 || true
  printf 'FAIL Prometheus did not report east-to-west ztunnel TCP rate\n' >&2
  exit 1
fi

kiali_pf_log="$(mktemp -t mesh-loop-phase05-kiali-pf.XXXXXX.log)"
kubectl --context kind-east -n istio-system port-forward svc/kiali 20001:20001 >"${kiali_pf_log}" 2>&1 &
kiali_pf_pid="$!"

if ! wait_for_http "http://127.0.0.1:20001/kiali/"; then
  cat "${kiali_pf_log}" >&2 || true
  printf 'FAIL Kiali was not reachable through port-forward\n' >&2
  exit 1
fi

if ! curl -fsS "http://127.0.0.1:20001/kiali/api/config" >/tmp/mesh-loop-phase05-kiali-config.json; then
  printf 'FAIL Kiali config API was not reachable\n' >&2
  exit 1
fi
if ! grep -q '"west"' /tmp/mesh-loop-phase05-kiali-config.json; then
  cat /tmp/mesh-loop-phase05-kiali-config.json >&2 || true
  printf 'FAIL Kiali config API did not include west cluster\n' >&2
  exit 1
fi
printf 'PASS Kiali discovered west as a remote cluster\n'

kiali_graph_url="http://127.0.0.1:20001/kiali/api/namespaces/graph?namespaces=${EAST_NS},${WEST_NS}&duration=600s&graphType=workload&ambientTraffic=total&rateTcp=sent&rateHttp=none&rateGrpc=none&refreshInterval=0"
kiali_graph_err="/tmp/mesh-loop-phase05-kiali-graph.err"
for _ in {1..30}; do
  kubectl --context kind-east -n "${EAST_NS}" exec "${curl_pod}" -- curl -fsS "http://${west_host}/" >/dev/null || true
  if curl -fsS "${kiali_graph_url}" >/tmp/mesh-loop-phase05-kiali-graph.json 2>"${kiali_graph_err}"; then
    if grep -Eq '"cluster"[[:space:]]*:[[:space:]]*"west"' /tmp/mesh-loop-phase05-kiali-graph.json \
      && grep -q "${WEST_SERVICE}" /tmp/mesh-loop-phase05-kiali-graph.json; then
      printf 'PASS Kiali graph API includes west cluster traffic for %s\n' "${WEST_SERVICE}"
      printf 'PASS phase05 multicluster ambient acceptance\n'
      exit 0
    fi
  fi
  sleep 5
done

cat "${kiali_graph_err}" >&2 || true
cat /tmp/mesh-loop-phase05-kiali-graph.json >&2 || true
printf 'FAIL Kiali graph API did not show the east-to-west edge\n' >&2
exit 1
