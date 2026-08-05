#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

federation_require_cmd docker
federation_require_cmd kind
federation_ensure_docker_running

federation_log 'Scoped teardown plan (clusters): mgmt b01-a b01-b b02-a b02-b'
federation_log 'Scoped teardown plan (networks): mesh-loop-federation-mgmt mesh-loop-federation-b01-a mesh-loop-federation-b01-b mesh-loop-federation-b02-a mesh-loop-federation-b02-b mesh-loop-federation-edge-b02-a mesh-loop-federation-edge-b02-b'
federation_log 'Retired legacy east/west clusters and mesh-mgmt/mesh-east/mesh-west networks are out of scope'

rc=0
for cluster in b02-b b02-a b01-b b01-a mgmt; do
  container="$(federation_expected_node_container "${cluster}")"
  if ! docker container inspect "${container}" >/dev/null 2>&1; then
    if federation_kind_cluster_exists "${cluster}"; then
      federation_warn "refusing inconsistent ${cluster}: Kind inventory exists without expected container ${container}"
      rc=1
      continue
    fi
    federation_log "Target cluster ${cluster} is already absent"
    continue
  fi
  if ! federation_target_cluster_owned "${cluster}"; then
    federation_warn "refusing to delete ${cluster}: it is not provably owned by the federation profile"
    rc=1
    continue
  fi
  federation_log "Deleting target Kind cluster ${cluster}"
  kind delete cluster --name "${cluster}"
done

for owner in b02-b b02-a; do
  network="$(federation_p3_edge_network "${owner}")"
  if ! federation_docker_network_exists "${network}"; then
    federation_log "P3 edge network ${network} is already absent"
    continue
  fi
  attached="$(federation_docker_network_container_count "${network}")"
  if [[ "${attached}" != '0' ]]; then
    federation_warn "refusing to remove ${network}: ${attached} container(s) remain attached"
    rc=1
    continue
  fi
  federation_log "Removing P3 edge network ${network}"
  docker network rm "${network}" >/dev/null
done

for cluster in b02-b b02-a b01-b b01-a mgmt; do
  network="$(federation_cluster_network "${cluster}")"
  if ! federation_docker_network_exists "${network}"; then
    federation_log "Target Docker network ${network} is already absent"
    continue
  fi

  attached="$(federation_docker_network_container_count "${network}")"
  if [[ "${attached}" != '0' ]]; then
    federation_warn "refusing to remove ${network}: ${attached} container(s) remain attached"
    rc=1
    continue
  fi
  federation_log "Removing target Docker network ${network}"
  docker network rm "${network}" >/dev/null
done

if (( rc != 0 )); then
  federation_die 'scoped teardown was incomplete; conflicting resources were left untouched'
fi

state_dir="$(federation_state_dir)"
for runtime_dir in "${state_dir}/pki" "${state_dir}/rendered"; do
  case "${runtime_dir}" in
    "${ROOT_DIR}/.demo/federation/pki" | "${ROOT_DIR}/.demo/federation/rendered") ;;
    *) federation_die "refusing unsafe runtime cleanup path: ${runtime_dir}" ;;
  esac
  if [[ -e "${runtime_dir}" ]]; then
    federation_log "Removing P2 runtime-only state ${runtime_dir}"
    rm -rf -- "${runtime_dir}"
  fi
done

federation_log 'Removed only the exact federation-profile clusters, dedicated/edge networks, and runtime PKI/rendered state'
