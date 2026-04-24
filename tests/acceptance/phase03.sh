#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl

make up

kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" wait \
  --for=condition=Available \
  deployment --all \
  --timeout=300s

kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" rollout status \
  statefulset/argocd-application-controller \
  --timeout=300s

for cluster in east west; do
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get secret "argocd-cluster-${cluster}" >/dev/null
  server="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get secret "argocd-cluster-${cluster}" -o jsonpath='{.data.server}' | base64 --decode)"
  printf 'PASS Argo CD cluster secret registered for %s at %s\n' "${cluster}" "${server}"
done

for resource in \
  appproject/mesh-loop \
  applicationset/mesh-loop-platform \
  applicationset/mesh-loop-apps \
  applicationset/mesh-loop-policies; do
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get "${resource}" >/dev/null
  printf 'PASS Argo CD resource exists: %s\n' "${resource}"
done

for _ in {1..180}; do
  sync_status="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application mesh-loop-root -o jsonpath='{.status.sync.status}' 2>/dev/null || true)"
  health_status="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application mesh-loop-root -o jsonpath='{.status.health.status}' 2>/dev/null || true)"

  if [[ "${sync_status}" == "Synced" && "${health_status}" == "Healthy" ]]; then
    break
  fi
  sleep 2
done

if [[ "${sync_status}" != "Synced" || "${health_status}" != "Healthy" ]]; then
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" describe application mesh-loop-root || true
  printf 'FAIL root app status sync=%s health=%s\n' "${sync_status:-unset}" "${health_status:-unset}" >&2
  exit 1
fi

printf 'PASS root app mesh-loop-root is Synced and Healthy\n'

mesh_apps="$(
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get applications \
    -l app.kubernetes.io/part-of=mesh-loop \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' \
    | sort
)"

if [[ "${mesh_apps}" != "mesh-loop-root" ]]; then
  printf 'FAIL expected only root Application, found: %s\n' "${mesh_apps:-none}" >&2
  exit 1
fi

printf 'PASS root app has no generated child Applications yet\n'
printf 'PASS phase03 argocd-root acceptance\n'
