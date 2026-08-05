#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

usage() {
  cat <<'EOF'
Usage: infra/bootstrap/federation/nuke.sh --plan
       infra/bootstrap/federation/nuke.sh --confirm-exact-federation-target

--plan prints the complete deletion boundary without changing runtime state.
The confirmation form removes only the five federation Kind clusters, their
seven dedicated Docker networks, and the ignored .demo/federation state tree.
EOF
}

print_plan() {
  federation_log "Resolved repository root: ${ROOT_DIR}"
  federation_log 'Scoped nuke targets (clusters): mgmt b01-a b01-b b02-a b02-b'
  federation_log 'Scoped nuke targets (networks): mesh-loop-federation-mgmt mesh-loop-federation-b01-a mesh-loop-federation-b01-b mesh-loop-federation-b02-a mesh-loop-federation-b02-b mesh-loop-federation-edge-b02-a mesh-loop-federation-edge-b02-b'
  federation_log "Scoped nuke target (ignored state): ${ROOT_DIR}/.demo/federation"
  federation_log "Committed evidence is preserved: ${ROOT_DIR}/docs/evidence/federation"
  federation_log 'Retired legacy clusters east/west, mesh-east/mesh-west networks, and all other paths are out of scope; a non-federation mgmt remains an explicit name collision'
}

case "${1:-}" in
  --plan)
    (($# == 1)) || { usage >&2; exit 2; }
    print_plan
    exit 0
    ;;
  --confirm-exact-federation-target)
    (($# == 1)) || { usage >&2; exit 2; }
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac

for command_name in cmp diff docker git kind mktemp sort; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running

state_dir="$(federation_state_dir)"
expected_state_dir="${ROOT_DIR}/.demo/federation"
[[ "${state_dir}" == "${expected_state_dir}" ]] || \
  federation_die "refusing ambiguous state path ${state_dir}; expected ${expected_state_dir}"
[[ ! -L "${ROOT_DIR}/.demo" ]] || federation_die 'refusing to traverse symlinked .demo parent'
[[ ! -L "${state_dir}" ]] || federation_die 'refusing to remove symlinked federation state'
[[ -z "$(git -C "${ROOT_DIR}" ls-files -- '.demo/federation')" ]] || \
  federation_die 'refusing to remove tracked content below .demo/federation'
git -C "${ROOT_DIR}" check-ignore -q -- '.demo/federation/.nuke-boundary-check' || \
  federation_die '.demo/federation is not inside the repository ignored-state boundary'

print_plan

is_expected_target_network() {
  case "$1" in
    mesh-loop-federation-mgmt | \
    mesh-loop-federation-b01-a | \
    mesh-loop-federation-b01-b | \
    mesh-loop-federation-b02-a | \
    mesh-loop-federation-b02-b | \
    mesh-loop-federation-edge-b02-a | \
    mesh-loop-federation-edge-b02-b) return 0 ;;
    *) return 1 ;;
  esac
}

validate_network_ownership() {
  local network="$1"
  local expected_subnet="$2"
  shift 2
  local allowed_containers=("$@")
  local actual_subnet
  local container
  local allowed
  local candidate

  federation_docker_network_exists "${network}" || return 0
  actual_subnet="$(federation_docker_network_subnet "${network}")"
  [[ "${actual_subnet}" == "${expected_subnet}" ]] || \
    federation_die "refusing ambiguous network ${network}: subnet ${actual_subnet:-none}, expected ${expected_subnet}"

  while IFS= read -r container; do
    [[ -n "${container}" ]] || continue
    allowed='false'
    for candidate in "${allowed_containers[@]}"; do
      if [[ "${container}" == "${candidate}" ]]; then
        allowed='true'
        break
      fi
    done
    [[ "${allowed}" == 'true' ]] || \
      federation_die "refusing ambiguous network ${network}: unexpected container ${container} is attached"
  done < <(docker network inspect "${network}" --format '{{range .Containers}}{{println .Name}}{{end}}' | sort)
}

for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  container="$(federation_expected_node_container "${cluster}")"
  if docker container inspect "${container}" >/dev/null 2>&1; then
    federation_target_cluster_conforms "${cluster}" || \
      federation_die "refusing ambiguous cluster ${cluster}: pinned image, Kind label, subnet, and federation network ownership were not all proven"
  elif federation_kind_cluster_exists "${cluster}"; then
    federation_die "refusing inconsistent cluster ${cluster}: Kind inventory exists without expected container ${container}"
  fi
done

while IFS= read -r network; do
  [[ -n "${network}" ]] || continue
  is_expected_target_network "${network}" || \
    federation_die "refusing unexpected target-prefixed Docker network ${network}"
done < <(docker network ls --format '{{.Name}}' | grep '^mesh-loop-federation-' || true)

validate_network_ownership \
  "$(federation_cluster_network mgmt)" "$(federation_cluster_network_subnet mgmt)" \
  mgmt-control-plane
for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  validate_network_ownership \
    "$(federation_cluster_network "${cluster}")" "$(federation_cluster_network_subnet "${cluster}")" \
    mgmt-control-plane "$(federation_expected_node_container "${cluster}")" \
    "$(federation_expected_node_container "$(federation_cluster_peer "${cluster}")")"
done
for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  validate_network_ownership \
    "$(federation_p3_edge_network "${owner}")" "$(federation_p3_edge_network_subnet "${owner}")" \
    b01-a-control-plane b01-b-control-plane "$(federation_expected_node_container "${owner}")"
done

snapshot_non_target_clusters() {
  while IFS= read -r cluster; do
    [[ -n "${cluster}" ]] || continue
    federation_is_target_cluster "${cluster}" || printf '%s\n' "${cluster}"
  done < <(kind get clusters 2>/dev/null)
}

snapshot_non_target_networks() {
  while IFS= read -r network; do
    [[ -n "${network}" ]] || continue
    is_expected_target_network "${network}" || printf '%s\n' "${network}"
  done < <(docker network ls --format '{{.Name}}')
}

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/mesh-loop-federation-nuke.XXXXXX")"
cleanup_tmp() {
  rm -f -- \
    "${tmp_dir}/pre-kind" "${tmp_dir}/post-kind" \
    "${tmp_dir}/pre-networks" "${tmp_dir}/post-networks"
  rmdir "${tmp_dir}" 2>/dev/null || true
}
trap cleanup_tmp EXIT

snapshot_non_target_clusters | sort >"${tmp_dir}/pre-kind"
snapshot_non_target_networks | sort >"${tmp_dir}/pre-networks"
evidence_tree_before="$(git -C "${ROOT_DIR}" rev-parse 'HEAD:docs/evidence/federation')"

"${ROOT_DIR}/infra/bootstrap/federation/down.sh"

for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  container="$(federation_expected_node_container "${cluster}")"
  docker container inspect "${container}" >/dev/null 2>&1 && \
    federation_die "target container ${container} survived scoped teardown"
  federation_kind_cluster_exists "${cluster}" && \
    federation_die "target cluster ${cluster} survived scoped teardown"
  federation_docker_network_exists "$(federation_cluster_network "${cluster}")" && \
    federation_die "target network $(federation_cluster_network "${cluster}") survived scoped teardown"
done
for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  federation_docker_network_exists "$(federation_p3_edge_network "${owner}")" && \
    federation_die "target edge network $(federation_p3_edge_network "${owner}") survived scoped teardown"
done

snapshot_non_target_clusters | sort >"${tmp_dir}/post-kind"
snapshot_non_target_networks | sort >"${tmp_dir}/post-networks"
if ! cmp -s "${tmp_dir}/pre-kind" "${tmp_dir}/post-kind"; then
  diff -u "${tmp_dir}/pre-kind" "${tmp_dir}/post-kind" >&2 || true
  federation_die 'non-target Kind inventory changed during scoped teardown'
fi
if ! cmp -s "${tmp_dir}/pre-networks" "${tmp_dir}/post-networks"; then
  diff -u "${tmp_dir}/pre-networks" "${tmp_dir}/post-networks" >&2 || true
  federation_die 'non-target Docker-network inventory changed during scoped teardown'
fi

[[ "$(git -C "${ROOT_DIR}" rev-parse 'HEAD:docs/evidence/federation')" == "${evidence_tree_before}" ]] || \
  federation_die 'committed federation evidence tree changed during teardown'

if [[ -e "${state_dir}" ]]; then
  federation_log "Removing exact ignored federation state ${state_dir}"
  rm -rf -- "${state_dir}"
fi
[[ ! -e "${state_dir}" ]] || federation_die "federation state survived exact nuke: ${state_dir}"

federation_log 'PASS exact federation nuke: target clusters, networks, and ignored state absent; non-target inventory and committed evidence preserved'
