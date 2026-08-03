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
  federation_wait_for_target_conformance "${cluster}" 30 || \
    federation_die "${cluster} is not an exact conforming federation target; refusing P3 rollback"
done

for source in b01-a b01-b; do
  context="$(federation_kind_context "${source}")"
  import_manifest="${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b01-import/${source}.yaml"
  federation_log "Removing only P3 imports from ${source}"
  kubectl --context "${context}" delete -f "${import_manifest}" --ignore-not-found >/dev/null
done

for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  context="$(federation_kind_context "${owner}")"
  export_manifest="${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b02-export/${owner}.yaml"
  federation_log "Removing only P3 export and edge gateway resources from ${owner}"
  kubectl --context "${context}" delete -f "${export_manifest}" --ignore-not-found >/dev/null
done

for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  network="$(federation_p3_edge_network "${owner}")"
  federation_docker_network_exists "${network}" || continue
  expected_containers="$(printf '%s\n' b01-a-control-plane b01-b-control-plane "$(federation_expected_node_container "${owner}")" | sort)"
  actual_containers="$(docker network inspect "${network}" --format '{{range .Containers}}{{println .Name}}{{end}}' | sed '/^$/d' | sort)"
  unexpected_containers="$(comm -13 <(printf '%s\n' "${expected_containers}") <(printf '%s\n' "${actual_containers}"))"
  [[ -z "${unexpected_containers}" ]] || \
    federation_die "refusing to remove ${network}; unexpected containers are attached: ${unexpected_containers}"
  while IFS= read -r container; do
    [[ -n "${container}" ]] || continue
    docker network disconnect "${network}" "${container}"
  done <<<"${actual_containers}"
  federation_log "Removing P3 edge network ${network}"
  docker network rm "${network}" >/dev/null
done

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  context="$(federation_kind_context "${cluster}")"
  peer="$(federation_cluster_peer "${cluster}")"
  remote_names="$(kubectl --context "${context}" -n istio-system get secrets \
    -l 'istio/multiCluster=true' -o json | jq -r '[.items[].metadata.name] | sort | join(" ")')"
  [[ "${remote_names}" == "istio-remote-secret-${peer}" ]] || \
    federation_die "${cluster} P2 remote-secret inventory changed during P3 rollback"
done

federation_log 'P3 rollback complete: P3 resources and edge networks are absent; P2 clusters, PKI, gateways, workloads, and remote secrets remain'
