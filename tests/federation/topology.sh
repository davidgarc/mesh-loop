#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"

# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

fail() {
  printf 'FAIL P1 topology: %s\n' "$*" >&2
  exit 1
}

wait_for_target_conformance() {
  local cluster="$1"

  # A freshly created Kind node can report Ready just before Docker's network
  # attachment metadata and Kind inventory are simultaneously observable.
  # Bound that control-plane race; never repair or rewrite a nonconforming
  # target in the acceptance test.
  for _ in {1..30}; do
    if federation_target_cluster_conforms "${cluster}"; then
      return 0
    fi
    sleep 1
  done
  return 1
}

tests/federation/static.sh
federation_require_runtime_cmds
federation_ensure_docker_running

expected_inventory="$(printf '%s\n' "${FEDERATION_CLUSTERS[@]}" | sort)"
actual_inventory=''
while IFS= read -r cluster; do
  [[ -n "${cluster}" ]] || continue
  federation_is_target_cluster "${cluster}" && actual_inventory="${actual_inventory}${cluster}"$'\n'
done < <(kind get clusters 2>/dev/null)
actual_inventory="$(printf '%s' "${actual_inventory}" | sed '/^$/d' | sort)"
[[ "${actual_inventory}" == "${expected_inventory}" ]] || \
  fail "target Kind inventory is not exactly the five required clusters; found: ${actual_inventory:-<empty>}"

expected_networks=''
for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  expected_networks="${expected_networks}$(federation_cluster_network "${cluster}")"$'\n'
done
expected_networks="$(printf '%s' "${expected_networks}" | sed '/^$/d' | sort)"
actual_networks="$(docker network ls --format '{{.Name}}' | grep '^mesh-loop-federation-' | sort || true)"
[[ "${actual_networks}" == "${expected_networks}" ]] || \
  fail "federation network inventory is not exact; found: ${actual_networks:-<empty>}"

printf '%-8s %-36s %-18s %-36s %s\n' 'CLUSTER' 'CLUSTER_UID' 'READY' 'NETWORK' 'DOMAIN/ROLE'
for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  wait_for_target_conformance "${cluster}" || fail "${cluster} does not conform to its exact target network/image"
  context="$(federation_kind_context "${cluster}")"
  network="$(federation_cluster_network "${cluster}")"
  domain="$(federation_cluster_domain "${cluster}")"
  role="$(federation_cluster_role "${cluster}")"

  total_nodes="$(kubectl --context "${context}" get nodes --no-headers | wc -l | tr -d ' ')"
  ready_nodes="$(kubectl --context "${context}" get nodes --no-headers | awk '$2 ~ /^Ready/ {count++} END {print count+0}')"
  [[ "${total_nodes}" != '0' && "${ready_nodes}" == "${total_nodes}" ]] || fail "${cluster} nodes are not all Ready"

  labeled_nodes="$(kubectl --context "${context}" get nodes \
    -l "mesh-loop.dev/profile=federation,mesh-loop.dev/cluster=${cluster},mesh-loop.dev/role=${role}" \
    --no-headers | wc -l | tr -d ' ')"
  [[ "${labeled_nodes}" == "${total_nodes}" ]] || fail "${cluster} node ownership labels are incomplete"
  if [[ "${cluster}" == 'mgmt' ]]; then
    domain_nodes="$(kubectl --context "${context}" get nodes -l mesh-loop.dev/domain --no-headers | wc -l | tr -d ' ')"
    [[ "${domain_nodes}" == '0' ]] || fail 'mgmt must not be labeled into B01 or B02'
  else
    domain_nodes="$(kubectl --context "${context}" get nodes -l "mesh-loop.dev/domain=${domain}" --no-headers | wc -l | tr -d ' ')"
    [[ "${domain_nodes}" == "${total_nodes}" ]] || fail "${cluster} is not labeled into ${domain}"
  fi

  ambient_namespaces="$(kubectl --context "${context}" get namespaces -l istio.io/dataplane-mode=ambient --no-headers 2>/dev/null | wc -l | tr -d ' ')"
  [[ "${ambient_namespaces}" == '0' ]] || fail "${cluster} contains ambient namespace enrollment"
  if kubectl --context "${context}" get pods -A --no-headers 2>/dev/null | awk '{print tolower($2)}' | grep -Eq '(ztunnel|waypoint)'; then
    fail "${cluster} contains a prohibited ztunnel or waypoint pod"
  fi
  suspicious_secrets="$(kubectl --context "${context}" get secrets -A --no-headers 2>/dev/null | awk 'tolower($2) ~ /(cacerts|remote-secret|root-key|ca-key|issuer|kubeconfig)/ {count++} END {print count+0}')"
  [[ "${suspicious_secrets}" == '0' ]] || fail "${cluster} contains workload CA or mesh-discovery secret names in P1"
  opaque_secrets="$(kubectl --context "${context}" get secrets -A --no-headers 2>/dev/null | awk '$3 == "Opaque" {count++} END {print count+0}')"
  [[ "${opaque_secrets}" == '0' ]] || fail "${cluster} contains unexpected Opaque secret material in P1"
  remote_secret_labels="$(kubectl --context "${context}" get secrets -A -l 'istio/multiCluster=true' --no-headers 2>/dev/null | wc -l | tr -d ' ')"
  [[ "${remote_secret_labels}" == '0' ]] || fail "${cluster} contains an Istio mesh-discovery credential"
  [[ "$(kubectl --context "${context}" get namespace istio-system --ignore-not-found --no-headers 2>/dev/null | wc -l | tr -d ' ')" == '0' ]] || \
    fail "${cluster} already contains istio-system; P1 must stop before Istio installation"

  cluster_uid="$(kubectl --context "${context}" get namespace kube-system -o jsonpath='{.metadata.uid}')"
  subnet="$(federation_docker_network_subnet "${network}")"
  attached="$(federation_docker_network_container_count "${network}")"
  [[ "${attached}" == '1' ]] || fail "${network} must contain only its one target node"
  printf '%-8s %-36s %s/%-15s %-36s %s/%s (%s)\n' \
    "${cluster}" "${cluster_uid}" "${ready_nodes}" "${total_nodes}" "${network}" "${domain}" "${role}" "${subnet}"
done

mgmt_non_control_pods="$(kubectl --context kind-mgmt get pods -A --no-headers | awk '$1 !~ /^(kube-system|kube-public|kube-node-lease|default|local-path-storage)$/ {count++} END {print count+0}')"
mgmt_app_services="$(kubectl --context kind-mgmt get services -A --no-headers | awk '!($1 == "default" && $2 == "kubernetes") && $1 !~ /^(kube-system|kube-public|kube-node-lease|local-path-storage)$/ {count++} END {print count+0}')"
[[ "${mgmt_non_control_pods}" == '0' ]] || fail "mgmt contains ${mgmt_non_control_pods} non-control pod(s)"
[[ "${mgmt_app_services}" == '0' ]] || fail "mgmt contains ${mgmt_app_services} application service(s)"

printf 'PASS P1 topology: five Ready isolated clusters; mgmt control-only; no Istio, ambient, workload CA, or remote-secret state\n'
