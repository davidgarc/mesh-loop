#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"

# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

fail() {
  printf 'FAIL P2 cleanup: %s\n' "$*" >&2
  exit 1
}

federation_require_cmd docker
federation_require_cmd kind
federation_ensure_docker_running

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/mesh-loop-p1-cleanup.XXXXXX")"
cleanup_tmp() {
  rm -f "${tmp_dir}/pre-kind" "${tmp_dir}/post-kind" "${tmp_dir}/pre-networks" "${tmp_dir}/post-networks"
  rmdir "${tmp_dir}"
}
trap cleanup_tmp EXIT

snapshot_non_target_clusters() {
  while IFS= read -r cluster; do
    [[ -n "${cluster}" ]] || continue
    if ! federation_is_target_cluster "${cluster}"; then
      printf '%s\n' "${cluster}"
    elif [[ "${cluster}" == 'mgmt' ]] && ! federation_target_cluster_owned mgmt; then
      # A retired-demo/unknown mgmt is non-target state and must survive this target teardown unchanged.
      printf '%s\n' "${cluster}"
    fi
  done < <(kind get clusters 2>/dev/null)
}

snapshot_non_target_networks() {
  while IFS= read -r network; do
    is_target=0
    for cluster in "${FEDERATION_CLUSTERS[@]}"; do
      if [[ "${network}" == "$(federation_cluster_network "${cluster}")" ]]; then
        is_target=1
        break
      fi
    done
    for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
      if [[ "${network}" == "$(federation_p3_edge_network "${owner}")" ]]; then
        is_target=1
        break
      fi
    done
    (( is_target == 1 )) || printf '%s\n' "${network}"
  done < <(docker network ls --format '{{.Name}}')
}

snapshot_non_target_clusters | sort >"${tmp_dir}/pre-kind"
snapshot_non_target_networks | sort >"${tmp_dir}/pre-networks"

"${ROOT_DIR}/infra/bootstrap/federation/down.sh"

for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  federation_kind_cluster_exists "${cluster}" && fail "target cluster ${cluster} survived teardown"
  network="$(federation_cluster_network "${cluster}")"
  federation_docker_network_exists "${network}" && fail "target network ${network} survived teardown"
done
for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  edge_network="$(federation_p3_edge_network "${owner}")"
  federation_docker_network_exists "${edge_network}" && fail "P3 edge network ${edge_network} survived teardown"
done
[[ ! -e "${ROOT_DIR}/.demo/federation/pki" ]] || fail 'P2 PKI runtime state survived teardown'
[[ ! -e "${ROOT_DIR}/.demo/federation/rendered" ]] || fail 'P2 rendered runtime state survived teardown'

snapshot_non_target_clusters | sort >"${tmp_dir}/post-kind"
snapshot_non_target_networks | sort >"${tmp_dir}/post-networks"
cmp -s "${tmp_dir}/pre-kind" "${tmp_dir}/post-kind" || fail 'non-target Kind inventory changed during teardown'
cmp -s "${tmp_dir}/pre-networks" "${tmp_dir}/post-networks" || fail 'non-target Docker-network inventory changed during teardown'

printf 'PASS P2 cleanup: exact target clusters/networks and PKI/rendered state absent; non-target inventory preserved\n'
