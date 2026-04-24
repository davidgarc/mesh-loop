#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase1_cmds
ensure_docker_running

for cluster in "${CLUSTERS[@]}"; do
  context="$(kind_context "${cluster}")"
  network="$(cluster_network "${cluster}")"

  printf '\n[%s]\n' "${cluster}"
  if ! kind_cluster_exists "${cluster}"; then
    printf 'cluster: missing\n'
    continue
  fi

  printf 'network: %s (%s)\n' "${network}" "$(docker_network_subnet "${network}")"
  kubectl --context "${context}" get nodes

  if kubectl --context "${context}" get namespace metallb-system >/dev/null 2>&1; then
    kubectl --context "${context}" -n metallb-system get pods
    kubectl --context "${context}" -n metallb-system get ipaddresspool,l2advertisement 2>/dev/null || true
  else
    printf 'metallb: not installed\n'
  fi

  if [[ "${cluster}" == "mgmt" ]]; then
    if kubectl --context "${context}" get namespace "${GITEA_NAMESPACE}" >/dev/null 2>&1; then
      kubectl --context "${context}" -n "${GITEA_NAMESPACE}" get pods,svc,pvc
    else
      printf 'gitea: not installed\n'
    fi

    if kubectl --context "${context}" get namespace "${ARGOCD_NAMESPACE}" >/dev/null 2>&1; then
      kubectl --context "${context}" -n "${ARGOCD_NAMESPACE}" get pods
      kubectl --context "${context}" -n "${ARGOCD_NAMESPACE}" get application,applicationset,appproject 2>/dev/null || true
    else
      printf 'argocd: not installed\n'
    fi
  fi
done
