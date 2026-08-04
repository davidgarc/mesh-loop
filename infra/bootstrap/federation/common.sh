#!/usr/bin/env bash

# Dedicated constants and helpers for the additive federation profile. This file
# intentionally does not source infra/lib/common.sh, whose cluster and network
# names belong to the retired legacy ambient demo and remain outside target commands.

FEDERATION_CLUSTERS=(mgmt b01-a b01-b b02-a b02-b)
FEDERATION_WORKLOAD_CLUSTERS=(b01-a b01-b b02-a b02-b)
FEDERATION_RETIRED_LEGACY_CLUSTERS=(east west)
FEDERATION_IN_DOMAIN_REMOTE_PAIRS=(b01-a:b01-b b01-b:b01-a b02-a:b02-b b02-b:b02-a)
FEDERATION_P3_EDGE_OWNERS=(b02-a b02-b)

FEDERATION_KIND_VERSION="v0.31.0"
FEDERATION_KUBERNETES_VERSION="v1.35.0"
FEDERATION_NODE_IMAGE="kindest/node:v1.35.0@sha256:452d707d4862f52530247495d180205e029056831160e22870e37e3f6c1ac31f"

# These are target pins for dependent work packages. P1 records them but does
# not install Istio, Gateway API, MetalLB, or Argo CD.
FEDERATION_ISTIO_VERSION="1.30.3"
FEDERATION_GATEWAY_API_VERSION="v1.5.1"
FEDERATION_METALLB_VERSION="v0.15.3"
FEDERATION_ARGOCD_VERSION="v3.3.7"

FEDERATION_B01_MESH_ID="b01-mesh"
FEDERATION_B02_MESH_ID="b02-mesh"
FEDERATION_B01_TRUST_DOMAIN="b01.mesh.local"
FEDERATION_B02_TRUST_DOMAIN="b02.mesh.local"

federation_log() {
  printf '[mesh-loop] federation: %s\n' "$*"
}

federation_warn() {
  printf '[mesh-loop] federation: WARN: %s\n' "$*" >&2
}

federation_die() {
  printf '[mesh-loop] federation: ERROR: %s\n' "$*" >&2
  exit 1
}

federation_require_cmd() {
  command -v "$1" >/dev/null 2>&1 || federation_die "missing required command: $1"
}

federation_require_runtime_cmds() {
  federation_require_cmd docker
  federation_require_cmd kind
  federation_require_cmd kubectl
}

federation_ensure_docker_running() {
  docker info >/dev/null 2>&1 || federation_die "Docker is not running or is not reachable"
}

federation_is_target_cluster() {
  case "$1" in
    mgmt | b01-a | b01-b | b02-a | b02-b) return 0 ;;
    *) return 1 ;;
  esac
}

federation_cluster_network() {
  case "$1" in
    mgmt) printf '%s\n' 'mesh-loop-federation-mgmt' ;;
    b01-a) printf '%s\n' 'mesh-loop-federation-b01-a' ;;
    b01-b) printf '%s\n' 'mesh-loop-federation-b01-b' ;;
    b02-a) printf '%s\n' 'mesh-loop-federation-b02-a' ;;
    b02-b) printf '%s\n' 'mesh-loop-federation-b02-b' ;;
    *) federation_die "unknown federation cluster: $1" ;;
  esac
}

federation_cluster_network_subnet() {
  case "$1" in
    mgmt) printf '%s\n' '10.211.0.0/16' ;;
    b01-a) printf '%s\n' '10.212.0.0/16' ;;
    b01-b) printf '%s\n' '10.213.0.0/16' ;;
    b02-a) printf '%s\n' '10.214.0.0/16' ;;
    b02-b) printf '%s\n' '10.215.0.0/16' ;;
    *) federation_die "unknown federation cluster: $1" ;;
  esac
}

federation_p3_edge_network() {
  case "$1" in
    b02-a) printf '%s\n' 'mesh-loop-federation-edge-b02-a' ;;
    b02-b) printf '%s\n' 'mesh-loop-federation-edge-b02-b' ;;
    *) federation_die "cluster $1 does not own a P3 edge network" ;;
  esac
}

federation_p3_edge_network_subnet() {
  case "$1" in
    b02-a) printf '%s\n' '10.216.0.0/16' ;;
    b02-b) printf '%s\n' '10.217.0.0/16' ;;
    *) federation_die "cluster $1 does not own a P3 edge network" ;;
  esac
}

federation_p3_gateway_ip() {
  case "$1" in
    b02-a) printf '%s\n' '10.216.255.200' ;;
    b02-b) printf '%s\n' '10.217.255.200' ;;
    *) federation_die "cluster $1 does not own a P3 gateway address" ;;
  esac
}

federation_p3_service_host() {
  case "$1" in
    b02-a) printf '%s\n' 'pricing-b02-a.pricing.svc.cluster.local' ;;
    b02-b) printf '%s\n' 'pricing-b02-b.pricing.svc.cluster.local' ;;
    *) federation_die "cluster $1 does not own a P3 export host" ;;
  esac
}

federation_p3_service_vip() {
  case "$1" in
    b02-a) printf '%s\n' '240.20.0.1' ;;
    b02-b) printf '%s\n' '240.20.0.2' ;;
    *) federation_die "cluster $1 does not own a P3 import VIP" ;;
  esac
}

federation_cluster_domain() {
  case "$1" in
    mgmt) printf '%s\n' 'none' ;;
    b01-a | b01-b) printf '%s\n' 'b01' ;;
    b02-a | b02-b) printf '%s\n' 'b02' ;;
    *) federation_die "unknown federation cluster: $1" ;;
  esac
}

federation_cluster_role() {
  case "$1" in
    mgmt) printf '%s\n' 'management' ;;
    b01-a | b01-b | b02-a | b02-b) printf '%s\n' 'workload' ;;
    *) federation_die "unknown federation cluster: $1" ;;
  esac
}

federation_domain_label() {
  case "$1" in
    b01) printf '%s\n' 'B01' ;;
    b02) printf '%s\n' 'B02' ;;
    *) federation_die "unknown federation domain: $1" ;;
  esac
}

federation_cluster_mesh_id() {
  case "$1" in
    b01-a | b01-b) printf '%s\n' "${FEDERATION_B01_MESH_ID}" ;;
    b02-a | b02-b) printf '%s\n' "${FEDERATION_B02_MESH_ID}" ;;
    mgmt) printf '%s\n' 'none' ;;
    *) federation_die "unknown federation cluster: $1" ;;
  esac
}

federation_cluster_trust_domain() {
  case "$1" in
    b01-a | b01-b) printf '%s\n' "${FEDERATION_B01_TRUST_DOMAIN}" ;;
    b02-a | b02-b) printf '%s\n' "${FEDERATION_B02_TRUST_DOMAIN}" ;;
    mgmt) printf '%s\n' 'none' ;;
    *) federation_die "unknown federation cluster: $1" ;;
  esac
}

federation_cluster_mesh_network() {
  case "$1" in
    b01-a) printf '%s\n' 'b01-a-network' ;;
    b01-b) printf '%s\n' 'b01-b-network' ;;
    b02-a) printf '%s\n' 'b02-a-network' ;;
    b02-b) printf '%s\n' 'b02-b-network' ;;
    mgmt) printf '%s\n' 'none' ;;
    *) federation_die "unknown federation cluster: $1" ;;
  esac
}

federation_cluster_peer() {
  case "$1" in
    b01-a) printf '%s\n' 'b01-b' ;;
    b01-b) printf '%s\n' 'b01-a' ;;
    b02-a) printf '%s\n' 'b02-b' ;;
    b02-b) printf '%s\n' 'b02-a' ;;
    *) federation_die "cluster $1 has no in-domain workload peer" ;;
  esac
}

federation_cluster_app_namespace() {
  case "$1" in
    b01-a | b01-b) printf '%s\n' 'checkout' ;;
    b02-a | b02-b) printf '%s\n' 'pricing' ;;
    *) federation_die "cluster $1 has no P2 workload namespace" ;;
  esac
}

federation_cluster_app_name() {
  federation_cluster_app_namespace "$1"
}

federation_kind_context() {
  printf 'kind-%s\n' "$1"
}

federation_kind_cluster_exists() {
  kind get clusters 2>/dev/null | grep -Fxq "$1"
}

federation_docker_network_exists() {
  docker network inspect "$1" >/dev/null 2>&1
}

federation_docker_network_subnet() {
  docker network inspect "$1" \
    --format '{{range .IPAM.Config}}{{if .Subnet}}{{.Subnet}}{{end}}{{end}}'
}

federation_docker_network_container_count() {
  docker network inspect "$1" --format '{{len .Containers}}'
}

federation_expected_node_container() {
  printf '%s-control-plane\n' "$1"
}

federation_node_has_kind_label() {
  local cluster="$1"
  local container="$2"
  [[ "$(docker inspect -f '{{index .Config.Labels "io.x-k8s.kind.cluster"}}' "${container}" 2>/dev/null || true)" == "${cluster}" ]]
}

federation_node_attached_to_network() {
  local container="$1"
  local network="$2"
  docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}' "${container}" 2>/dev/null \
    | grep -Fxq "${network}"
}

federation_node_ipv4_on_network() {
  local cluster="$1"
  local network="$2"
  local container
  container="$(federation_expected_node_container "${cluster}")"
  docker inspect -f "{{with index .NetworkSettings.Networks \"${network}\"}}{{.IPAddress}}{{end}}" "${container}"
}

federation_connect_node_to_network() {
  local cluster="$1"
  local network="$2"
  local container
  local gateway_priority
  container="$(federation_expected_node_container "${cluster}")"
  if federation_node_attached_to_network "${container}" "${network}"; then
    gateway_priority="$(docker inspect -f "{{with index .NetworkSettings.Networks \"${network}\"}}{{.GwPriority}}{{end}}" "${container}")"
    if [[ "${gateway_priority}" == '-1' ]]; then
      return
    fi
    federation_log "Correcting ${container} peer-network gateway priority on ${network}"
    docker network disconnect "${network}" "${container}"
  fi
  federation_log "Attaching ${container} to transit network ${network}"
  # A peer network is transit-only. A negative gateway priority preserves the
  # node's own dedicated network as its default route across container restarts.
  docker network connect --gw-priority=-1 "${network}" "${container}"
}

federation_ensure_p3_edge_network() {
  local owner="$1"
  local network
  local expected_subnet
  local actual_subnet
  local expected_containers
  local actual_containers
  local unexpected_containers

  network="$(federation_p3_edge_network "${owner}")"
  expected_subnet="$(federation_p3_edge_network_subnet "${owner}")"
  if federation_docker_network_exists "${network}"; then
    actual_subnet="$(federation_docker_network_subnet "${network}")"
    [[ "${actual_subnet}" == "${expected_subnet}" ]] || \
      federation_die "Docker network ${network} has subnet ${actual_subnet}; expected ${expected_subnet}"
    expected_containers="$(printf '%s\n' b01-a-control-plane b01-b-control-plane "$(federation_expected_node_container "${owner}")" | sort)"
    actual_containers="$(docker network inspect "${network}" --format '{{range .Containers}}{{println .Name}}{{end}}' | sed '/^$/d' | sort)"
    unexpected_containers="$(comm -13 <(printf '%s\n' "${expected_containers}") <(printf '%s\n' "${actual_containers}"))"
    [[ -z "${unexpected_containers}" ]] || \
      federation_die "refusing to reuse ${network}; unexpected containers are attached: ${unexpected_containers}"
    return
  fi

  federation_log "Creating P3 edge network ${network} (${expected_subnet})"
  docker network create --driver bridge --subnet "${expected_subnet}" "${network}" >/dev/null
}

federation_connect_p3_edge_networks() {
  local owner
  local network
  local cluster
  for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
    network="$(federation_p3_edge_network "${owner}")"
    federation_ensure_p3_edge_network "${owner}"
    for cluster in b01-a b01-b "${owner}"; do
      federation_connect_node_to_network "${cluster}" "${network}"
    done
  done
}

federation_connect_in_domain_networks() {
  local cluster
  local peer
  for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
    peer="$(federation_cluster_peer "${cluster}")"
    federation_connect_node_to_network "${peer}" "$(federation_cluster_network "${cluster}")"
  done
}

federation_state_dir() {
  printf '%s\n' "${ROOT_DIR}/.demo/federation"
}

federation_istio_platform() {
  case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) printf '%s\n' 'osx-arm64' ;;
    Darwin-x86_64) printf '%s\n' 'osx-amd64' ;;
    Linux-aarch64 | Linux-arm64) printf '%s\n' 'linux-arm64' ;;
    Linux-x86_64) printf '%s\n' 'linux-amd64' ;;
    *) federation_die "unsupported host platform: $(uname -s)-$(uname -m)" ;;
  esac
}

federation_istio_home() {
  printf '%s\n' "$(federation_state_dir)/downloads/istio-${FEDERATION_ISTIO_VERSION}"
}

federation_istioctl() {
  printf '%s/bin/istioctl\n' "$(federation_istio_home)"
}

# A cluster is target-owned only when its Kind label and dedicated federation
# network both match. This marker prevents teardown from deleting a same-named
# non-target Kind cluster; it is especially important for shared name `mgmt`.
federation_target_cluster_owned() {
  local cluster="$1"
  local container
  local network

  container="$(federation_expected_node_container "${cluster}")"
  # `kind get clusters` is itself a Docker-label query and can briefly omit a
  # newly created or restarted container under load. Prove ownership directly
  # from the expected container, exact Kind label, and dedicated network.
  docker container inspect "${container}" >/dev/null 2>&1 || return 1
  federation_node_has_kind_label "${cluster}" "${container}" || return 1

  network="$(federation_cluster_network "${cluster}")"
  federation_docker_network_exists "${network}" || return 1
  federation_node_attached_to_network "${container}" "${network}" || return 1
}

federation_target_cluster_conforms() {
  local cluster="$1"
  local container
  local network
  local expected_subnet
  local actual_subnet
  local actual_image

  federation_target_cluster_owned "${cluster}" || return 1
  container="$(federation_expected_node_container "${cluster}")"
  network="$(federation_cluster_network "${cluster}")"
  expected_subnet="$(federation_cluster_network_subnet "${cluster}")"
  federation_docker_network_exists "${network}" || return 1
  actual_subnet="$(federation_docker_network_subnet "${network}")"
  [[ "${actual_subnet}" == "${expected_subnet}" ]] || return 1
  federation_node_attached_to_network "${container}" "${network}" || return 1
  actual_image="$(docker inspect -f '{{.Config.Image}}' "${container}")"
  [[ "${actual_image}" == "${FEDERATION_NODE_IMAGE}" ]] || return 1
}

federation_wait_for_target_conformance() {
  local cluster="$1"
  local attempts="${2:-30}"
  local _

  # Kind/API readiness can precede simultaneous visibility of Docker's label,
  # image, and network metadata after a full node restart. This is read-only:
  # a genuinely nonconforming target remains a hard failure.
  for _ in $(seq 1 "${attempts}"); do
    federation_target_cluster_conforms "${cluster}" && return 0
    sleep 1
  done
  return 1
}

federation_ensure_network() {
  local cluster="$1"
  local network
  local expected_subnet
  local actual_subnet

  network="$(federation_cluster_network "${cluster}")"
  expected_subnet="$(federation_cluster_network_subnet "${cluster}")"
  if federation_docker_network_exists "${network}"; then
    actual_subnet="$(federation_docker_network_subnet "${network}")"
    [[ "${actual_subnet}" == "${expected_subnet}" ]] || \
      federation_die "Docker network ${network} has subnet ${actual_subnet}; expected ${expected_subnet}"
    federation_log "Docker network ${network} already exists (${actual_subnet})"
    return
  fi

  federation_log "Creating Docker network ${network} (${expected_subnet})"
  docker network create --driver bridge --subnet "${expected_subnet}" "${network}" >/dev/null
}

federation_start_cluster_container() {
  local cluster="$1"
  local container
  local running

  container="$(federation_expected_node_container "${cluster}")"
  running="$(docker inspect -f '{{.State.Running}}' "${container}" 2>/dev/null || true)"
  if [[ "${running}" != 'true' ]]; then
    federation_log "Starting ${container}"
    docker start "${container}" >/dev/null
  fi
}

federation_wait_for_cluster_ready() {
  local cluster="$1"
  local context
  context="$(federation_kind_context "${cluster}")"
  federation_log "Waiting for every node in ${context} to be Ready"
  # During a full Kind-node restart the API can briefly accept the connection
  # before its RBAC/bootstrap controllers are ready. Retry those transient
  # authorization or discovery failures within the same five-minute bound.
  for _ in $(seq 1 100); do
    if kubectl --context "${context}" wait --for=condition=Ready nodes --all --timeout=2s >/dev/null 2>&1; then
      return
    fi
    sleep 1
  done
  federation_die "nodes in ${context} did not become Ready"
}
