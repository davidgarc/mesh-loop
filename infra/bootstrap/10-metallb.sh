#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase1_cmds
ensure_docker_running

GENERATED_DIR="${ROOT_DIR}/infra/metallb/generated"
mkdir -p "${GENERATED_DIR}"

for cluster in "${CLUSTERS[@]}"; do
  context="$(kind_context "${cluster}")"
  network="$(cluster_network "${cluster}")"
  subnet="$(docker_network_subnet "${network}")"
  pool="$(derive_metallb_pool "${subnet}")"
  config="${GENERATED_DIR}/${cluster}.yaml"

  log "Installing MetalLB ${METALLB_VERSION} on ${context}"
  kubectl --context "${context}" apply -f "${METALLB_MANIFEST_URL}"

  kubectl --context "${context}" wait \
    --for=condition=Established \
    crd/ipaddresspools.metallb.io \
    --timeout=120s

  kubectl --context "${context}" -n metallb-system wait \
    --for=condition=Available \
    deployment/controller \
    --timeout=180s

  kubectl --context "${context}" -n metallb-system rollout status \
    daemonset/speaker \
    --timeout=180s

  cat >"${config}" <<YAML
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: mesh-loop-pool
  namespace: metallb-system
spec:
  addresses:
    - ${pool}
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: mesh-loop-l2
  namespace: metallb-system
YAML

  log "Applying MetalLB pool for ${context}: ${pool} derived from ${network} (${subnet})"
  kubectl --context "${context}" apply -f "${config}"
done

log "MetalLB is configured on all clusters"
