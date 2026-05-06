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

eastwest_gateway_service_name() {
  local cluster="$1"
  local context
  local svc_name

  context="$(kind_context "${cluster}")"
  svc_name="$(
    kubectl --context "${context}" -n istio-system get service \
      -l gateway.networking.k8s.io/gateway-name=istio-eastwestgateway \
      -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true
  )"
  if [[ -z "${svc_name}" ]]; then
    svc_name="istio-eastwestgateway"
  fi
  printf '%s\n' "${svc_name}"
}

ensure_eastwest_gateway_ready() {
  local cluster="$1"
  local context
  local svc_name
  local external_ip
  local programmed

  context="$(kind_context "${cluster}")"
  if ! kubectl --context "${context}" -n istio-system get gateway istio-eastwestgateway \
    >/dev/null 2>&1; then
    die "${cluster} istio-eastwestgateway Gateway is missing"
  fi

  for attempt in {1..120}; do
    if (( attempt == 1 || attempt % 15 == 0 )); then
      kubectl --context "${context}" -n istio-system annotate gateway istio-eastwestgateway \
        "mesh-loop.dev/reconcile-at=$(date +%s)" --overwrite >/dev/null 2>&1 || true
    fi

    svc_name="$(eastwest_gateway_service_name "${cluster}")"
    programmed="$(
      kubectl --context "${context}" -n istio-system get gateway istio-eastwestgateway \
        -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}' 2>/dev/null || true
    )"
    external_ip="$(
      kubectl --context "${context}" -n istio-system get service "${svc_name}" \
        -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true
    )"

    if [[ "${programmed}" == "True" && -n "${external_ip}" ]]; then
      kubectl --context "${context}" -n istio-system rollout status deployment \
        -l gateway.networking.k8s.io/gateway-name=istio-eastwestgateway \
        --timeout=180s >/dev/null
      kubectl --context "${context}" -n istio-system annotate gateway istio-eastwestgateway \
        mesh-loop.dev/reconcile-at- >/dev/null 2>&1 || true
      log "${cluster} east-west gateway is ready at ${external_ip}"
      return 0
    fi

    sleep 2
  done

  kubectl --context "${context}" -n istio-system get gateway,svc,deploy,pod || true
  die "${cluster} east-west gateway did not become Programmed with a LoadBalancer IP"
}

pricing_waypoint_service_name() {
  local cluster="$1"
  local context
  local svc_name

  context="$(kind_context "${cluster}")"
  svc_name="$(
    kubectl --context "${context}" -n pricing get service \
      -l gateway.networking.k8s.io/gateway-name=pricing-waypoint \
      -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true
  )"
  if [[ -z "${svc_name}" ]]; then
    svc_name="pricing-waypoint"
  fi
  printf '%s\n' "${svc_name}"
}

ensure_pricing_waypoint_ready() {
  local cluster="$1"
  local context
  local svc_name
  local programmed

  context="$(kind_context "${cluster}")"
  if ! kubectl --context "${context}" -n pricing get gateway pricing-waypoint \
    >/dev/null 2>&1; then
    die "${cluster} pricing-waypoint Gateway is missing"
  fi

  for attempt in {1..120}; do
    if (( attempt == 1 || attempt % 15 == 0 )); then
      kubectl --context "${context}" -n pricing annotate gateway pricing-waypoint \
        "mesh-loop.dev/reconcile-at=$(date +%s)" --overwrite >/dev/null 2>&1 || true
    fi

    svc_name="$(pricing_waypoint_service_name "${cluster}")"
    programmed="$(
      kubectl --context "${context}" -n pricing get gateway pricing-waypoint \
        -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}' 2>/dev/null || true
    )"

    if [[ "${programmed}" == "True" ]] &&
      kubectl --context "${context}" -n pricing get service "${svc_name}" >/dev/null 2>&1 &&
      kubectl --context "${context}" -n pricing get serviceaccount pricing-waypoint >/dev/null 2>&1; then
      kubectl --context "${context}" -n pricing label service "${svc_name}" \
        istio.io/global=true --overwrite >/dev/null
      kubectl --context "${context}" -n pricing rollout status deployment \
        -l gateway.networking.k8s.io/gateway-name=pricing-waypoint \
        --timeout=180s >/dev/null
      kubectl --context "${context}" -n pricing annotate gateway pricing-waypoint \
        mesh-loop.dev/reconcile-at- >/dev/null 2>&1 || true
      log "${cluster} pricing waypoint is ready"
      return 0
    fi

    sleep 2
  done

  kubectl --context "${context}" -n pricing get gateway,svc,deploy,pod,sa || true
  die "${cluster} pricing waypoint did not become Programmed"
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
  local gw_priority

  if docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}' "${container}" \
    | grep -Fxq "${network}"; then
    gw_priority="$(
      docker inspect -f "{{with index .NetworkSettings.Networks \"${network}\"}}{{.GwPriority}}{{end}}" \
        "${container}"
    )"
    if [[ "${gw_priority}" == "-1000" ]]; then
      log "${container} is already attached to ${network}"
      return
    fi

    log "Reattaching ${container} to ${network} with non-default gateway priority"
    docker network disconnect "${network}" "${container}"
    docker network connect --gw-priority -1000 "${network}" "${container}"
    return
  fi

  log "Attaching ${container} to Docker network ${network}"
  docker network connect --gw-priority -1000 "${network}" "${container}"
}

ensure_kind_node_ip() {
  local cluster="$1"
  local container
  local network
  local node_ip
  local current_flags

  network="$(cluster_network "${cluster}")"
  while IFS= read -r container; do
    node_ip="$(
      docker inspect -f "{{with index .NetworkSettings.Networks \"${network}\"}}{{.IPAddress}}{{end}}" \
        "${container}"
    )"
    [[ -n "${node_ip}" ]] || die "could not determine ${network} IP for ${container}"

    current_flags="$(docker exec "${container}" cat /var/lib/kubelet/kubeadm-flags.env)"
    if [[ "${current_flags}" == *"--node-ip=${node_ip}"* ]]; then
      continue
    fi

    log "Setting ${container} kubelet node-ip to ${node_ip}"
    docker exec "${container}" bash -c "
      set -euo pipefail
      if grep -q -- '--node-ip=' /var/lib/kubelet/kubeadm-flags.env; then
        sed -i -E 's/--node-ip=[^ ]+/--node-ip=${node_ip}/' /var/lib/kubelet/kubeadm-flags.env
      else
        sed -i -E 's/\"$/ --node-ip=${node_ip}\"/' /var/lib/kubelet/kubeadm-flags.env
      fi
      systemctl restart kubelet
    "
  done < <(kind_node_containers "${cluster}")
}

cluster_control_plane_ip() {
  local cluster="$1"
  local network

  network="$(cluster_network "${cluster}")"
  docker inspect -f "{{with index .NetworkSettings.Networks \"${network}\"}}{{.IPAddress}}{{end}}" \
    "${cluster}-control-plane"
}

cluster_api_server_ip() {
  local cluster="$1"
  local ip

  ip="$(docker exec "${cluster}-control-plane" \
    openssl x509 -in /etc/kubernetes/pki/apiserver.crt -noout -ext subjectAltName \
    | tr ',' '\n' \
    | sed -n 's/.*IP Address:\(10\.[0-9.]*\).*/\1/p' \
    | grep -Ev '^(10\.96\.0\.1|127\.0\.0\.1)$' \
    | head -n 1)"

  [[ -n "${ip}" ]] || die "could not determine API server certificate IP for ${cluster}"
  printf '%s\n' "${ip}"
}

wait_for_cluster_ready() {
  local cluster="$1"
  local context

  context="$(kind_context "${cluster}")"
  log "Waiting for nodes in ${context} to be Ready"
  for _ in {1..90}; do
    if kubectl --context "${context}" wait --for=condition=Ready nodes --all --timeout=10s; then
      return 0
    fi
    sleep 2
  done
  die "nodes in ${context} did not become Ready"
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

argocd_admin_password() {
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get secret argocd-initial-admin-secret \
    -o jsonpath='{.data.password}' \
    | base64 --decode
}
