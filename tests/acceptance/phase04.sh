#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl
require_cmd curl

TEST_NS="phase04-ambient"

cleanup() {
  kubectl --context kind-east delete namespace "${TEST_NS}" --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
  if [[ -n "${kiali_pf_pid:-}" ]]; then
    kill "${kiali_pf_pid}" >/dev/null 2>&1 || true
  fi
  if [[ -n "${ztunnel_pf_pid:-}" ]]; then
    kill "${ztunnel_pf_pid}" >/dev/null 2>&1 || true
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

trap cleanup EXIT

make up

for app in \
  platform-east \
  east-cert-manager \
  east-istio-cacerts \
  east-istio-base \
  east-istiod \
  east-istio-cni \
  east-ztunnel \
  east-kube-prometheus-stack \
  east-kiali; do
  wait_for_app "${app}"
done

kubectl --context kind-east -n istio-system rollout status deployment/istiod --timeout=180s
kubectl --context kind-east -n istio-system rollout status daemonset/istio-cni-node --timeout=180s
kubectl --context kind-east -n istio-system rollout status daemonset/ztunnel --timeout=180s

printf 'PASS istiod, istio-cni, and ztunnel are running on east\n'

if kubectl --context kind-east -n istio-system get pods \
  -o go-template='{{range .items}}{{if index .metadata.annotations "sidecar.istio.io/status"}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' \
  | grep -q .; then
  printf 'FAIL sidecar container detected in istio-system\n' >&2
  exit 1
fi
printf 'PASS no sidecar containers detected in istio-system\n'

kiali_pf_log="$(mktemp -t mesh-loop-kiali-pf.XXXXXX.log)"
kubectl --context kind-east -n istio-system port-forward svc/kiali 20001:20001 >"${kiali_pf_log}" 2>&1 &
kiali_pf_pid="$!"

if wait_for_http "http://127.0.0.1:20001/kiali/" || wait_for_http "https://127.0.0.1:20001/kiali/"; then
  printf 'PASS Kiali is reachable through port-forward\n'
else
  cat "${kiali_pf_log}" >&2 || true
  printf 'FAIL Kiali was not reachable through port-forward\n' >&2
  exit 1
fi

kubectl --context kind-east create namespace "${TEST_NS}" --dry-run=client -o yaml \
  | kubectl --context kind-east apply -f -
kubectl --context kind-east label namespace "${TEST_NS}" istio.io/dataplane-mode=ambient --overwrite

kubectl --context kind-east -n "${TEST_NS}" apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: nginx
  labels:
    app: nginx
spec:
  replicas: 1
  selector:
    matchLabels:
      app: nginx
  template:
    metadata:
      labels:
        app: nginx
    spec:
      nodeSelector:
        kubernetes.io/hostname: east-worker
      containers:
        - name: nginx
          image: nginx:1.29.3-alpine
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: nginx
spec:
  selector:
    app: nginx
  ports:
    - name: http
      port: 80
      targetPort: 80
---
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

kubectl --context kind-east -n "${TEST_NS}" rollout status deployment/nginx --timeout=180s
kubectl --context kind-east -n "${TEST_NS}" rollout status deployment/curl --timeout=180s

if kubectl --context kind-east -n "${TEST_NS}" get pods -o jsonpath='{range .items[*]}{.spec.containers[*].name}{"\n"}{end}' | grep -q 'istio-proxy'; then
  printf 'FAIL sidecar container detected in ambient test namespace\n' >&2
  exit 1
fi

curl_pod="$(kubectl --context kind-east -n "${TEST_NS}" get pod -l app=curl -o jsonpath='{.items[0].metadata.name}')"
for _ in {1..10}; do
  kubectl --context kind-east -n "${TEST_NS}" exec "${curl_pod}" -- curl -fsS http://nginx/ >/dev/null
done

printf 'PASS ambient test workload traffic succeeded without sidecars\n'

ztunnel_pod="$(kubectl --context kind-east -n istio-system get pod -l app=ztunnel --field-selector spec.nodeName=east-worker -o jsonpath='{.items[0].metadata.name}')"
ztunnel_pf_log="$(mktemp -t mesh-loop-ztunnel-pf.XXXXXX.log)"
kubectl --context kind-east -n istio-system port-forward "pod/${ztunnel_pod}" 15020:15020 >"${ztunnel_pf_log}" 2>&1 &
ztunnel_pf_pid="$!"

for _ in {1..60}; do
  if curl -fsS http://127.0.0.1:15020/stats/prometheus >/tmp/mesh-loop-ztunnel-metrics.txt 2>/dev/null; then
    break
  fi
  if curl -fsS http://127.0.0.1:15020/metrics >/tmp/mesh-loop-ztunnel-metrics.txt 2>/dev/null; then
    break
  fi
  sleep 2
done

if ! grep -q 'istio_tcp_connections_opened_total' /tmp/mesh-loop-ztunnel-metrics.txt; then
  cat "${ztunnel_pf_log}" >&2 || true
  printf 'FAIL ztunnel TCP metrics were not available\n' >&2
  exit 1
fi

if ! grep 'istio_tcp_connections_opened_total' /tmp/mesh-loop-ztunnel-metrics.txt \
  | grep 'connection_security_policy="mutual_tls"' \
  | grep -q 'source_workload_namespace="phase04-ambient"'; then
  grep 'istio_tcp_connections_opened_total' /tmp/mesh-loop-ztunnel-metrics.txt >&2 || true
  printf 'FAIL did not find mutual_tls ztunnel metric for phase04-ambient\n' >&2
  exit 1
fi

printf 'PASS ztunnel reported mutual_tls traffic for ambient namespace\n'
printf 'PASS phase04 east-platform acceptance\n'
