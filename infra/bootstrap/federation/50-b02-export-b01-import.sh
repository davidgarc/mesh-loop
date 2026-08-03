#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

for command_name in docker jq kind kubectl; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  context="$(federation_kind_context "${cluster}")"
  federation_wait_for_target_conformance "${cluster}" 30 || \
    federation_die "${cluster} is not an exact conforming federation target; refusing P3 mutation"
  mesh_config="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  if grep -Eq 'caCertificates:|trustDomainAliases:' <<<"${mesh_config}"; then
    federation_die "${cluster} already has foreign-root or trust-alias state; P3 requires local roots only"
  fi
  remote_names="$(kubectl --context "${context}" -n istio-system get secrets \
    -l 'istio/multiCluster=true' -o json | jq -r '[.items[].metadata.name] | sort | join(" ")')"
  [[ "${remote_names}" == "istio-remote-secret-$(federation_cluster_peer "${cluster}")" ]] || \
    federation_die "${cluster} remote-secret inventory is not the exact P2 in-domain peer"
done

for source in b01-a b01-b; do
  source_node="$(federation_expected_node_container "${source}")"
  for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
    if federation_node_attached_to_network "${source_node}" "$(federation_cluster_network "${owner}")"; then
      federation_die "${source_node} is directly attached to ${owner}'s internal Docker network"
    fi
  done
done

for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  context="$(federation_kind_context "${owner}")"
  host="$(federation_p3_service_host "${owner}")"
  kubectl --context "${context}" -n pricing get service "${host%%.*}" >/dev/null 2>&1 || \
    federation_die "${owner} does not own the declared export Service ${host}"
  gateway_mode="$(kubectl --context "${context}" -n istio-system get gateway cross-network-gateway \
    -o json | jq -r '.spec.servers[] | select(.port.number == 15443) | .tls.mode')"
  [[ "${gateway_mode}" == 'AUTO_PASSTHROUGH' ]] || \
    federation_die "${owner} lacks its P2 AUTO_PASSTHROUGH gateway on 15443"
done

federation_connect_p3_edge_networks

for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  context="$(federation_kind_context "${owner}")"
  export_manifest="${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b02-export/${owner}.yaml"
  federation_log "Applying B02-owned ${owner} export and edge gateway service"
  kubectl --context "${context}" apply -f "${export_manifest}" >/dev/null
done

for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  context="$(federation_kind_context "${owner}")"
  expected_ip="$(federation_p3_gateway_ip "${owner}")"
  service="istio-federation-gateway-${owner}"
  actual_ip=''
  for _ in $(seq 1 60); do
    actual_ip="$(kubectl --context "${context}" -n istio-system get service "${service}" \
      -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
    [[ "${actual_ip}" == "${expected_ip}" ]] && break
    sleep 2
  done
  [[ "${actual_ip}" == "${expected_ip}" ]] || \
    federation_die "${owner} edge gateway did not obtain exact address ${expected_ip}"
done

for source in b01-a b01-b; do
  context="$(federation_kind_context "${source}")"
  import_manifest="${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b01-import/${source}.yaml"
  federation_log "Applying explicit B01 imports in ${source}"
  kubectl --context "${context}" apply -f "${import_manifest}" >/dev/null
done

federation_log 'P3 route ready with local roots only: two B02 exports, two B01 imports, and two B02-owned pass-through edge gateways'
