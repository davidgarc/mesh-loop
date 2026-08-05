#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

for command_name in curl docker helm kind kubectl tar; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  federation_target_cluster_owned "${cluster}" || \
    federation_die "${cluster} is not an exact federation-owned target; refusing P2 reconciliation"
  kubectl --context "$(federation_kind_context "${cluster}")" -n istio-system get secret cacerts >/dev/null 2>&1 || \
    federation_die "${cluster} lacks its cluster-local cacerts issuer; run 20-pki.sh first"
done

state_dir="$(federation_state_dir)"
download_dir="${state_dir}/downloads"
istio_home="$(federation_istio_home)"
istio_platform="$(federation_istio_platform)"
istio_archive="${download_dir}/istio-${FEDERATION_ISTIO_VERSION}-${istio_platform}.tar.gz"
metallb_manifest="${download_dir}/metallb-${FEDERATION_METALLB_VERSION}.yaml"

download_if_missing() {
  local url="$1"
  local output="$2"
  if [[ ! -s "${output}" ]]; then
    federation_log "Downloading pinned artifact ${url}"
    curl --fail --location --retry 3 --output "${output}" "${url}"
  fi
}

install_control_plane() {
  local cluster="$1"
  local domain
  local context
  local domain_values
  local cluster_values

  domain="$(federation_cluster_domain "${cluster}")"
  context="$(federation_kind_context "${cluster}")"
  domain_values="${ROOT_DIR}/gitops/federation/domains/${domain}/mesh-config/istiod-values.yaml"
  cluster_values="${ROOT_DIR}/gitops/federation/platform/${cluster}/istiod-values.yaml"
  federation_log "Installing Istio ${FEDERATION_ISTIO_VERSION} sidecar control plane in ${cluster}"
  kubectl --context "${context}" label namespace istio-system \
    "topology.istio.io/network=$(federation_cluster_mesh_network "${cluster}")" --overwrite >/dev/null
  helm upgrade --install istio-base "${istio_home}/manifests/charts/base" \
    --kube-context "${context}" --namespace istio-system --wait --timeout 5m >/dev/null
  helm upgrade --install istiod "${istio_home}/manifests/charts/istio-control/istio-discovery" \
    --kube-context "${context}" --namespace istio-system \
    --values "${domain_values}" --values "${cluster_values}" \
    --wait --timeout 5m >/dev/null
  kubectl --context "${context}" -n istio-system rollout status deployment/istiod --timeout=240s >/dev/null
}

install_eastwest_gateway() {
  local cluster="$1"
  local domain
  local context
  local mesh_network

  domain="$(federation_cluster_domain "${cluster}")"
  context="$(federation_kind_context "${cluster}")"
  mesh_network="$(federation_cluster_mesh_network "${cluster}")"
  federation_log "Installing same-domain east-west gateway for ${cluster}/${mesh_network}"
  kubectl --context "${context}" apply -f "${metallb_manifest}" >/dev/null
  kubectl --context "${context}" -n metallb-system rollout status deployment/controller --timeout=240s >/dev/null
  kubectl --context "${context}" -n metallb-system rollout status daemonset/speaker --timeout=240s >/dev/null
  kubectl --context "${context}" apply \
    -f "${ROOT_DIR}/gitops/federation/platform/${cluster}/metallb-pool.yaml" >/dev/null
  helm upgrade --install istio-eastwestgateway "${istio_home}/manifests/charts/gateway" \
    --kube-context "${context}" --namespace istio-system \
    --set name=istio-eastwestgateway \
    --set networkGateway="${mesh_network}" \
    --set autoscaling.enabled=false --set replicaCount=1 \
    --wait --timeout 5m >/dev/null
  kubectl --context "${context}" apply \
    -f "${ROOT_DIR}/gitops/federation/domains/${domain}/mesh-config/eastwest-gateway.yaml" >/dev/null
  kubectl --context "${context}" -n istio-system rollout status \
    deployment/istio-eastwestgateway --timeout=240s >/dev/null
}

install_workload() {
  local cluster="$1"
  local context
  local namespace
  local app

  context="$(federation_kind_context "${cluster}")"
  namespace="$(federation_cluster_app_namespace "${cluster}")"
  app="$(federation_cluster_app_name "${cluster}")"
  federation_log "Reconciling deterministic ${app} workload with ${cluster} marker"
  kubectl --context "${context}" apply \
    -f "${ROOT_DIR}/gitops/federation/apps/${cluster}/${app}.yaml" >/dev/null
  kubectl --context "${context}" -n "${namespace}" rollout status \
    "deployment/${app}" --timeout=240s >/dev/null
  kubectl --context "${context}" -n "${namespace}" rollout status \
    "deployment/${app}-client" --timeout=240s >/dev/null
}

mkdir -p "${download_dir}"
chmod 0700 "${state_dir}" "${download_dir}"
download_if_missing \
  "https://github.com/istio/istio/releases/download/${FEDERATION_ISTIO_VERSION}/istio-${FEDERATION_ISTIO_VERSION}-${istio_platform}.tar.gz" \
  "${istio_archive}"
if [[ ! -x "${istio_home}/bin/istioctl" ]]; then
  tar -xzf "${istio_archive}" -C "${download_dir}"
fi
download_if_missing \
  "https://raw.githubusercontent.com/metallb/metallb/${FEDERATION_METALLB_VERSION}/config/manifests/metallb-native.yaml" \
  "${metallb_manifest}"

# The two nodes in each business domain join both domain-local Docker networks.
# No node is ever attached to a foreign business-domain network.
federation_connect_in_domain_networks
for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  install_control_plane "${cluster}"
  install_eastwest_gateway "${cluster}"
  install_workload "${cluster}"
done

federation_log 'P2 GitOps manifests reconciled directly to workload clusters; mgmt remains control-only and key-free'
