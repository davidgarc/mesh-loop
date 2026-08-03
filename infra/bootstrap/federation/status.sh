#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

federation_require_runtime_cmds
federation_ensure_docker_running

rc=0
mgmt_reachable=0
printf '%-8s %-12s %-7s %-36s %s\n' 'CLUSTER' 'STATE' 'READY' 'NETWORK' 'DOMAIN/ROLE'
for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  network="$(federation_cluster_network "${cluster}")"
  domain="$(federation_cluster_domain "${cluster}")"
  role="$(federation_cluster_role "${cluster}")"
  if ! federation_kind_cluster_exists "${cluster}"; then
    printf '%-8s %-12s %-7s %-36s %s/%s\n' "${cluster}" 'absent' '-' "${network}" "${domain}" "${role}"
    rc=1
    continue
  fi
  if ! federation_target_cluster_conforms "${cluster}"; then
    printf '%-8s %-12s %-7s %-36s %s/%s\n' "${cluster}" 'CONFLICT' '-' "${network}" "${domain}" "${role}"
    rc=1
    continue
  fi

  context="$(federation_kind_context "${cluster}")"
  if ! kubectl --context "${context}" get --raw=/readyz --request-timeout=3s >/dev/null 2>&1; then
    printf '%-8s %-12s %-7s %-36s %s/%s\n' "${cluster}" 'unreachable' '-' "${network}" "${domain}" "${role}"
    rc=1
    continue
  fi
  [[ "${cluster}" != 'mgmt' ]] || mgmt_reachable=1
  total_nodes="$(kubectl --context "${context}" get nodes --no-headers 2>/dev/null | wc -l | tr -d ' ')"
  ready_nodes="$(kubectl --context "${context}" get nodes --no-headers 2>/dev/null | awk '$2 ~ /^Ready/ {count++} END {print count+0}')"
  if [[ "${total_nodes}" == '0' || "${ready_nodes}" != "${total_nodes}" ]]; then
    state='not-ready'
    rc=1
  else
    state='target'
  fi
  printf '%-8s %-12s %s/%-5s %-36s %s/%s\n' "${cluster}" "${state}" "${ready_nodes}" "${total_nodes}" "${network}" "${domain}" "${role}"
done

printf '\n%-36s %-18s %s\n' 'NETWORK' 'SUBNET' 'ATTACHED'
for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  network="$(federation_cluster_network "${cluster}")"
  expected_subnet="$(federation_cluster_network_subnet "${cluster}")"
  if federation_docker_network_exists "${network}"; then
    actual_subnet="$(federation_docker_network_subnet "${network}")"
    attached="$(federation_docker_network_container_count "${network}")"
    printf '%-36s %-18s %s\n' "${network}" "${actual_subnet}" "${attached}"
    [[ "${actual_subnet}" == "${expected_subnet}" ]] || rc=1
  else
    printf '%-36s %-18s %s\n' "${network}" 'absent' '0'
    rc=1
  fi
done

if (( mgmt_reachable == 1 )); then
  non_control_pods="$(kubectl --context kind-mgmt get pods -A --no-headers 2>/dev/null | awk '$1 !~ /^(kube-system|kube-public|kube-node-lease|default|local-path-storage)$/ {count++} END {print count+0}')"
  app_services="$(kubectl --context kind-mgmt get services -A --no-headers 2>/dev/null | awk '!($1 == "default" && $2 == "kubernetes") && $1 !~ /^(kube-system|kube-public|kube-node-lease|local-path-storage)$/ {count++} END {print count+0}')"
  suspicious_secrets="$(kubectl --context kind-mgmt get secrets -A --no-headers 2>/dev/null | awk 'tolower($2) ~ /(cacerts|remote-secret|root-key|ca-key|issuer|kubeconfig)/ {count++} END {print count+0}')"
  opaque_secrets="$(kubectl --context kind-mgmt get secrets -A --no-headers 2>/dev/null | awk '$3 == "Opaque" {count++} END {print count+0}')"
  remote_secret_labels="$(kubectl --context kind-mgmt get secrets -A -l 'istio/multiCluster=true' --no-headers 2>/dev/null | wc -l | tr -d ' ')"
  printf '\nmgmt control-only: non-control pods=%s app services=%s suspicious names=%s opaque secrets=%s remote-secret labels=%s\n' \
    "${non_control_pods}" "${app_services}" "${suspicious_secrets}" "${opaque_secrets}" "${remote_secret_labels}"
  if [[ "${non_control_pods}" != '0' || "${app_services}" != '0' || "${suspicious_secrets}" != '0' || "${opaque_secrets}" != '0' || "${remote_secret_labels}" != '0' ]]; then
    rc=1
  fi
fi

printf '\n%-8s %-12s %-21s %-21s %-12s %s\n' 'CLUSTER' 'MESH' 'TRUST DOMAIN' 'ISTIO NETWORK' 'SIDECARS' 'REMOTE PEER'
for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  context="$(federation_kind_context "${cluster}")"
  mesh="$(federation_cluster_mesh_id "${cluster}")"
  trust_domain="$(federation_cluster_trust_domain "${cluster}")"
  mesh_network="$(federation_cluster_mesh_network "${cluster}")"
  peer="$(federation_cluster_peer "${cluster}")"
  if ! kubectl --context "${context}" get --raw=/readyz --request-timeout=3s >/dev/null 2>&1; then
    printf '%-8s %-12s %-21s %-21s %-12s %s\n' "${cluster}" "${mesh}" "${trust_domain}" "${mesh_network}" '-' '-'
    rc=1
    continue
  fi
  sidecars="$(kubectl --context "${context}" get pods -A \
    -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.name}{"\n"}{end}{end}' 2>/dev/null | grep -c '^istio-proxy$' || true)"
  remote_names="$(kubectl --context "${context}" -n istio-system get secrets -l 'istio/multiCluster=true' \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | sort)"
  [[ "${remote_names}" == "istio-remote-secret-${peer}" ]] || rc=1
  if ! kubectl --context "${context}" -n istio-system get secret cacerts >/dev/null 2>&1; then
    rc=1
  fi
  printf '%-8s %-12s %-21s %-21s %-12s %s\n' \
    "${cluster}" "${mesh}" "${trust_domain}" "${mesh_network}" "${sidecars}" "${remote_names:-missing}"
done

printf 'pins: kind=%s kubernetes=%s istio=%s gateway-api=%s metallb=%s argocd=%s\n' \
  "${FEDERATION_KIND_VERSION}" "${FEDERATION_KUBERNETES_VERSION}" "${FEDERATION_ISTIO_VERSION}" \
  "${FEDERATION_GATEWAY_API_VERSION}" "${FEDERATION_METALLB_VERSION}" "${FEDERATION_ARGOCD_VERSION}"

exit "${rc}"
