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

    if kubectl --context "${context}" -n portal get deployment portal-api >/dev/null 2>&1; then
      printf '\nportal db counts:\n'
      kubectl --context "${context}" -n portal exec deployment/portal-api -- \
        python -c 'import sqlite3; db="/data/portal.db"; c=sqlite3.connect(db); print("apps:", c.execute("select count(*) from apps").fetchone()[0]); print("access_requests:", c.execute("select count(*) from access_requests").fetchone()[0])' \
        2>/dev/null || printf 'portal db: unavailable\n'
    fi
  fi
done

if [[ -d "${ROOT_DIR}/.demo/port-forwards" ]]; then
  printf '\n[demo links]\n'
  find "${ROOT_DIR}/.demo/port-forwards" -maxdepth 1 -name '*.pid' -print 2>/dev/null | sort | while read -r pid_file; do
    name="$(basename "${pid_file}" .pid)"
    pid="$(cat "${pid_file}")"
    if kill -0 "${pid}" >/dev/null 2>&1; then
      printf '%s: running pid=%s\n' "${name}" "${pid}"
    else
      printf '%s: stopped pid=%s\n' "${name}" "${pid}"
    fi
  done
fi
