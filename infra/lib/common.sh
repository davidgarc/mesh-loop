#!/usr/bin/env bash

CLUSTERS=(mgmt east west)
KIND_NODE_IMAGE="kindest/node:v1.31.6"
METALLB_VERSION="v0.15.3"
METALLB_MANIFEST_URL="https://raw.githubusercontent.com/metallb/metallb/${METALLB_VERSION}/config/manifests/metallb-native.yaml"
GITEA_VERSION="1.26.0"
GITEA_IMAGE="gitea/gitea:${GITEA_VERSION}"
GIT_CLIENT_IMAGE="alpine/git:2.49.1"
GITEA_NAMESPACE="mesh-git"
GITEA_ALIAS_NAMESPACE="local"
GITEA_ADMIN_USER="mesh"
GITEA_ADMIN_PASSWORD="meshloopdemo"
GITEA_ADMIN_EMAIL="mesh@example.local"
GITEA_OWNER="mesh"
GITEA_REPO="gitops"
GITEA_LOCAL_PORT="${GITEA_LOCAL_PORT:-20080}"
ARGOCD_VERSION="v3.3.7"
ARGOCD_NAMESPACE="argocd"
ARGOCD_MANIFEST_URL="https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
ISTIO_VERSION="1.29.2"
CERT_MANAGER_VERSION="v1.20.2"
KUBE_PROMETHEUS_STACK_VERSION="84.0.1"
KIALI_VERSION="2.25.0"
SAMPLE_APP_VERSION="0.1.0"
PORTAL_API_VERSION="0.1.0"
PORTAL_WEB_VERSION="0.1.0"

repo_root() {
  cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd
}

log() {
  printf '[mesh-loop] %s\n' "$*"
}

warn() {
  printf '[mesh-loop] WARN: %s\n' "$*" >&2
}

die() {
  printf '[mesh-loop] ERROR: %s\n' "$*" >&2
  exit 1
}

require_cmd() {
  local cmd="$1"
  command -v "${cmd}" >/dev/null 2>&1 || die "missing required command: ${cmd}"
}

require_phase1_cmds() {
  require_cmd docker
  require_cmd kind
  require_cmd kubectl
}

require_phase2_cmds() {
  require_phase1_cmds
  require_cmd curl
  require_cmd git
  require_cmd openssl
}

require_phase3_cmds() {
  require_phase2_cmds
}

ensure_docker_running() {
  docker info >/dev/null 2>&1 || die "Docker is not running or is not reachable"
}

cluster_network() {
  case "$1" in
    mgmt) printf '%s\n' "mesh-mgmt" ;;
    east) printf '%s\n' "mesh-east" ;;
    west) printf '%s\n' "mesh-west" ;;
    *) die "unknown cluster: $1" ;;
  esac
}

cluster_subnet() {
  case "$1" in
    mgmt) printf '%s\n' "10.201.0.0/16" ;;
    east) printf '%s\n' "10.202.0.0/16" ;;
    west) printf '%s\n' "10.203.0.0/16" ;;
    *) die "unknown cluster: $1" ;;
  esac
}

kind_context() {
  printf 'kind-%s\n' "$1"
}

kind_cluster_exists() {
  local cluster="$1"
  kind get clusters 2>/dev/null | grep -Fxq "${cluster}"
}

export_kind_kubeconfig() {
  local cluster="$1"
  log "Exporting kubeconfig for $(kind_context "${cluster}")"
  kind export kubeconfig --name "${cluster}" >/dev/null
}

docker_network_exists() {
  docker network inspect "$1" >/dev/null 2>&1
}

docker_network_subnet() {
  local network="$1"
  docker network inspect "${network}" \
    --format '{{range .IPAM.Config}}{{if .Subnet}}{{.Subnet}}{{end}}{{end}}'
}

ensure_docker_network() {
  local cluster="$1"
  local network
  local expected_subnet
  local actual_subnet

  network="$(cluster_network "${cluster}")"
  expected_subnet="$(cluster_subnet "${cluster}")"

  if docker_network_exists "${network}"; then
    actual_subnet="$(docker_network_subnet "${network}")"
    if [[ "${actual_subnet}" != "${expected_subnet}" ]]; then
      die "Docker network ${network} exists with subnet ${actual_subnet}; expected ${expected_subnet}"
    fi
    log "Docker network ${network} already exists (${actual_subnet})"
    return
  fi

  log "Creating Docker network ${network} (${expected_subnet})"
  docker network create --driver bridge --subnet "${expected_subnet}" "${network}" >/dev/null
}

derive_metallb_pool() {
  local cidr="$1"
  local base
  local prefix
  local o1
  local o2
  local o3
  local o4

  IFS=/ read -r base prefix <<<"${cidr}"
  IFS=. read -r o1 o2 o3 o4 <<<"${base}"

  if [[ -z "${o1}" || -z "${o2}" || -z "${o3}" || -z "${o4}" ]]; then
    die "cannot derive MetalLB pool from malformed subnet: ${cidr}"
  fi

  case "${prefix}" in
    16) printf '%s.%s.255.200-%s.%s.255.250\n' "${o1}" "${o2}" "${o1}" "${o2}" ;;
    24) printf '%s.%s.%s.200-%s.%s.%s.250\n' "${o1}" "${o2}" "${o3}" "${o1}" "${o2}" "${o3}" ;;
    *) die "unsupported Docker network prefix for MetalLB pool derivation: ${cidr}" ;;
  esac
}

kind_node_containers() {
  local cluster="$1"
  printf '%s\n' "${cluster}-control-plane" "${cluster}-worker"
}

container_running() {
  local container="$1"
  [[ "$(docker inspect -f '{{.State.Running}}' "${container}" 2>/dev/null || true)" == "true" ]]
}

start_kind_node_containers() {
  local cluster="$1"
  local container

  while IFS= read -r container; do
    if docker container inspect "${container}" >/dev/null 2>&1 && ! container_running "${container}"; then
      log "Starting ${container}"
      docker start "${container}" >/dev/null
    fi
  done < <(kind_node_containers "${cluster}")
}

connect_container_to_network() {
  local container="$1"
  local network="$2"

  if docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}' "${container}" \
    | grep -Fxq "${network}"; then
    log "${container} is already attached to ${network}"
    return
  fi

  log "Attaching ${container} to Docker network ${network}"
  docker network connect "${network}" "${container}"
}

cluster_control_plane_ip() {
  local cluster="$1"
  local network

  network="$(cluster_network "${cluster}")"
  docker inspect -f "{{with index .NetworkSettings.Networks \"${network}\"}}{{.IPAddress}}{{end}}" \
    "${cluster}-control-plane"
}

wait_for_cluster_ready() {
  local cluster="$1"
  local context

  context="$(kind_context "${cluster}")"
  log "Waiting for nodes in ${context} to be Ready"
  kubectl --context "${context}" wait --for=condition=Ready nodes --all --timeout=180s
}

gitea_base_url() {
  printf 'http://127.0.0.1:%s\n' "${GITEA_LOCAL_PORT}"
}

gitea_git_push_url() {
  printf 'http://%s:%s@127.0.0.1:%s/%s/%s.git\n' \
    "${GITEA_ADMIN_USER}" \
    "${GITEA_ADMIN_PASSWORD}" \
    "${GITEA_LOCAL_PORT}" \
    "${GITEA_OWNER}" \
    "${GITEA_REPO}"
}

gitea_repo_url() {
  printf 'http://gitea.local/%s/%s\n' "${GITEA_OWNER}" "${GITEA_REPO}"
}

start_gitea_port_forward() {
  local log_file="$1"

  kubectl --context kind-mgmt -n "${GITEA_NAMESPACE}" port-forward \
    svc/gitea "${GITEA_LOCAL_PORT}:80" >"${log_file}" 2>&1 &
  printf '%s\n' "$!"
}

wait_for_gitea_http() {
  local base_url
  local i

  base_url="$(gitea_base_url)"
  for i in {1..60}; do
    if curl -fsS "${base_url}/api/healthz" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done

  die "Gitea did not become reachable through local port ${GITEA_LOCAL_PORT}"
}

gitea_api() {
  local method="$1"
  local path="$2"
  local data="${3:-}"
  local base_url

  base_url="$(gitea_base_url)"
  if [[ -n "${data}" ]]; then
    curl -fsS \
      -u "${GITEA_ADMIN_USER}:${GITEA_ADMIN_PASSWORD}" \
      -H "Content-Type: application/json" \
      -X "${method}" \
      --data "${data}" \
      "${base_url}${path}"
  else
    curl -fsS \
      -u "${GITEA_ADMIN_USER}:${GITEA_ADMIN_PASSWORD}" \
      -X "${method}" \
      "${base_url}${path}"
  fi
}
