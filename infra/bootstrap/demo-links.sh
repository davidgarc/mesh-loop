#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

DEMO_DIR="${ROOT_DIR}/.demo"
PF_DIR="${DEMO_DIR}/port-forwards"
HOSTS_BEGIN="# mesh-loop demo hosts begin"
HOSTS_END="# mesh-loop demo hosts end"
HOSTS_LINE="127.0.0.1 portal.mesh.local argocd.mesh.local kiali.mesh.local grafana.mesh.local"

usage() {
  printf 'usage: %s start|stop|hosts-add|hosts-remove\n' "$0" >&2
  exit 2
}

wait_for_http() {
  local url="$1"

  for _ in {1..60}; do
    if curl -fsSL "${url}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

remove_hosts_content() {
  awk -v begin="${HOSTS_BEGIN}" -v end="${HOSTS_END}" '
    $0 == begin { skip = 1; next }
    $0 == end { skip = 0; next }
    skip != 1 { print }
  ' /etc/hosts
}

write_hosts_content() {
  local tmp_file="$1"

  if [[ -w /etc/hosts ]]; then
    cat "${tmp_file}" >/etc/hosts
    return 0
  fi

  if command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1; then
    sudo cp "${tmp_file}" /etc/hosts
    return 0
  fi

  return 1
}

hosts_add() {
  local tmp_file

  if [[ "${MESH_LOOP_SKIP_HOSTS:-0}" == "1" ]]; then
    warn "Skipping /etc/hosts update because MESH_LOOP_SKIP_HOSTS=1"
    return 0
  fi

  tmp_file="$(mktemp -t mesh-loop-hosts.XXXXXX)"
  {
    remove_hosts_content
    printf '%s\n%s\n%s\n' "${HOSTS_BEGIN}" "${HOSTS_LINE}" "${HOSTS_END}"
  } >"${tmp_file}"

  if write_hosts_content "${tmp_file}"; then
    log "Configured demo hostnames in /etc/hosts"
  else
    warn "Could not update /etc/hosts non-interactively; use localhost URLs printed by make demo"
  fi
  rm -f "${tmp_file}"
}

hosts_remove() {
  local tmp_file

  if [[ "${MESH_LOOP_SKIP_HOSTS:-0}" == "1" ]]; then
    return 0
  fi

  tmp_file="$(mktemp -t mesh-loop-hosts.XXXXXX)"
  remove_hosts_content >"${tmp_file}"

  if write_hosts_content "${tmp_file}"; then
    log "Removed demo hostnames from /etc/hosts"
  else
    warn "Could not remove demo hostnames from /etc/hosts non-interactively"
  fi
  rm -f "${tmp_file}"
}

stop_one_port_forward() {
  local name="$1"
  local pid_file="${PF_DIR}/${name}.pid"
  local pid

  if [[ ! -f "${pid_file}" ]]; then
    return 0
  fi

  pid="$(cat "${pid_file}")"
  if [[ -n "${pid}" ]] && kill -0 "${pid}" >/dev/null 2>&1; then
    log "Stopping ${name} port-forward (${pid})"
    kill "${pid}" >/dev/null 2>&1 || true
    wait "${pid}" 2>/dev/null || true
  fi
  rm -f "${pid_file}"
}

stop_port_forwards() {
  mkdir -p "${PF_DIR}"
  stop_one_port_forward portal
  stop_one_port_forward argocd
  stop_one_port_forward kiali
  stop_one_port_forward grafana
}

start_port_forward() {
  local name="$1"
  local context="$2"
  local namespace="$3"
  local service="$4"
  local local_port="$5"
  local remote_port="$6"
  local wait_url="$7"
  local log_file="${PF_DIR}/${name}.log"
  local pid_file="${PF_DIR}/${name}.pid"
  local attempt

  for attempt in {1..5}; do
    stop_one_port_forward "${name}"
    log "Starting ${name} port-forward on 127.0.0.1:${local_port} (attempt ${attempt})"
    kubectl --context "${context}" -n "${namespace}" port-forward \
      "svc/${service}" "${local_port}:${remote_port}" >"${log_file}" 2>&1 &
    printf '%s\n' "$!" >"${pid_file}"

    if wait_for_http "${wait_url}"; then
      log "${name} is reachable at ${wait_url}"
      return 0
    fi

    cat "${log_file}" >&2 || true
    sleep 5
  done

  stop_one_port_forward "${name}"
  return 1
}

wait_for_deployment() {
  local context="$1"
  local namespace="$2"
  local deployment="$3"

  kubectl --context "${context}" -n "${namespace}" rollout status \
    "deployment/${deployment}" --timeout=180s >/dev/null
}

start_port_forwards() {
  require_cmd kubectl
  require_cmd curl
  mkdir -p "${PF_DIR}"

  wait_for_deployment kind-mgmt portal portal-web
  wait_for_deployment kind-mgmt "${ARGOCD_NAMESPACE}" argocd-server
  wait_for_deployment kind-east istio-system kiali
  wait_for_deployment kind-east observability kube-prometheus-stack-grafana

  start_port_forward portal kind-mgmt portal portal-web 23000 80 "http://127.0.0.1:23000/"
  start_port_forward argocd kind-mgmt "${ARGOCD_NAMESPACE}" argocd-server 23080 80 "http://127.0.0.1:23080/"
  start_port_forward kiali kind-east istio-system kiali 20001 20001 "http://127.0.0.1:20001/kiali/"
  start_port_forward grafana kind-east observability kube-prometheus-stack-grafana 23001 80 "http://127.0.0.1:23001/login"
  printf '%s\n' "enabled" >"${DEMO_DIR}/enabled"
}

case "${1:-}" in
  start)
    hosts_add
    start_port_forwards
    ;;
  stop)
    stop_port_forwards
    ;;
  hosts-add)
    hosts_add
    ;;
  hosts-remove)
    hosts_remove
    ;;
  *)
    usage
    ;;
esac
