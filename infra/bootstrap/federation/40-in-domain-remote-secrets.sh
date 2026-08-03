#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

for command_name in docker kind kubectl; do
  federation_require_cmd "${command_name}"
done
istioctl="$(federation_istioctl)"
[[ -x "${istioctl}" ]] || federation_die "pinned istioctl is absent; run 30-gitops.sh first"

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  federation_target_cluster_owned "${cluster}" || \
    federation_die "${cluster} is not an exact federation-owned target; refusing remote-secret mutation"
done

install_remote_secret() {
  local destination="$1"
  local remote="$2"
  local destination_domain
  local remote_domain
  local destination_network
  local remote_ip

  destination_domain="$(federation_cluster_domain "${destination}")"
  remote_domain="$(federation_cluster_domain "${remote}")"
  [[ "${destination_domain}" == "${remote_domain}" ]] || \
    federation_die "refusing cross-domain remote credential ${destination}->${remote}"

  destination_network="$(federation_cluster_network "${destination}")"
  remote_ip="$(federation_node_ipv4_on_network "${remote}" "${destination_network}")"
  [[ -n "${remote_ip}" ]] || \
    federation_die "${remote} is not attached to same-domain network ${destination_network}"

  federation_log "Installing same-domain discovery credential ${destination}->${remote}"
  "${istioctl}" --context "$(federation_kind_context "${remote}")" create-remote-secret \
    --name "${remote}" \
    --server "https://${remote_ip}:6443" \
    --tls-server-name "${remote}-control-plane" | \
    kubectl --context "$(federation_kind_context "${destination}")" apply -f - >/dev/null
}

federation_connect_in_domain_networks
for pair in "${FEDERATION_IN_DOMAIN_REMOTE_PAIRS[@]}"; do
  install_remote_secret "${pair%%:*}" "${pair##*:}"
done

federation_log 'P2 remote-secret graph ready: b01-a<->b01-b and b02-a<->b02-b only; zero cross-domain credentials'
