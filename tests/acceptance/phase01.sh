#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

NAMESPACE="mesh-loop-acceptance"
SERVICE="lb-check"

cleanup() {
  local cluster
  local context

  for cluster in "${CLUSTERS[@]}"; do
    context="$(kind_context "${cluster}")"
    kubectl --context "${context}" delete namespace "${NAMESPACE}" --ignore-not-found=true --wait=false >/dev/null 2>&1 || true
  done
}

wait_for_lb_ip() {
  local context="$1"
  local ip

  for _ in {1..60}; do
    ip="$(kubectl --context "${context}" -n "${NAMESPACE}" get service "${SERVICE}" \
      -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
    if [[ -n "${ip}" ]]; then
      printf '%s\n' "${ip}"
      return 0
    fi
    sleep 2
  done

  return 1
}

assert_node_on_network() {
  local cluster="$1"
  local network="$2"
  local container="${cluster}-control-plane"

  docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}' "${container}" \
    | grep -Fxq "${network}"
}

trap cleanup EXIT

make up

for cluster in "${CLUSTERS[@]}"; do
  context="$(kind_context "${cluster}")"
  network="$(cluster_network "${cluster}")"

  printf '\nChecking %s\n' "${context}"
  kubectl --context "${context}" wait --for=condition=Ready nodes --all --timeout=180s

  if ! assert_node_on_network "${cluster}" "${network}"; then
    printf 'FAIL %s control-plane is not attached to Docker network %s\n' "${cluster}" "${network}" >&2
    exit 1
  fi

  kubectl --context "${context}" -n metallb-system get pods
  kubectl --context "${context}" -n metallb-system get ipaddresspool mesh-loop-pool >/dev/null

  kubectl --context "${context}" apply -f - <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: ${NAMESPACE}
---
apiVersion: v1
kind: Service
metadata:
  name: ${SERVICE}
  namespace: ${NAMESPACE}
spec:
  type: LoadBalancer
  selector:
    app: ${SERVICE}
  ports:
    - name: http
      port: 80
      targetPort: 8080
YAML

  ip="$(wait_for_lb_ip "${context}")"
  printf 'PASS %s assigned LoadBalancer IP %s on %s\n' "${context}" "${ip}" "${network}"
done

printf '\nPASS phase01 kind-metallb acceptance\n'
