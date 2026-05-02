#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

DEMO_DIR="${ROOT_DIR}/.demo"
HOSTS_BEGIN="# mesh-loop demo hosts begin"
HOSTS_END="# mesh-loop demo hosts end"
HOSTS_LINE="127.0.0.1 portal.mesh.local argocd.mesh.local kiali.mesh.local grafana.mesh.local"

usage() {
  printf 'usage: %s start|stop|hosts-add|hosts-remove\n' "$0" >&2
  exit 2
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

  if grep -Fxq "${HOSTS_LINE}" /etc/hosts 2>/dev/null; then
    log "Demo hostnames already present in /etc/hosts"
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
    warn "Could not update /etc/hosts non-interactively. Run \`sudo make demo-hosts\` once, or set MESH_LOOP_SKIP_HOSTS=1 and use http://127.0.0.1/ + Host headers."
  fi
  rm -f "${tmp_file}"
}

hosts_remove() {
  local tmp_file

  if [[ "${MESH_LOOP_SKIP_HOSTS:-0}" == "1" ]]; then
    return 0
  fi

  if ! grep -Fq "${HOSTS_BEGIN}" /etc/hosts 2>/dev/null; then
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

wait_for_ingress() {
  local hostname="$1"
  local path="${2:-/}"

  for _ in {1..60}; do
    local code
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 -H "Host: ${hostname}" "http://127.0.0.1${path}" 2>/dev/null || true)"
    if [[ "${code}" == "200" || "${code}" == "302" ]]; then
      return 0
    fi
    sleep 2
  done
  return 1
}

wait_for_kiali_endpoints() {
  for _ in {1..60}; do
    local count
    count="$(kubectl --context kind-mgmt -n ingress-bridges get endpoints kiali-east \
      -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null | wc -w | tr -d ' ' || true)"
    if [[ "${count}" -gt 0 ]]; then
      return 0
    fi
    sleep 2
  done
  return 1
}

start_links() {
  require_cmd kubectl
  require_cmd curl
  mkdir -p "${DEMO_DIR}"

  log "Waiting for cross-cluster bridge endpoints"
  if wait_for_kiali_endpoints; then
    log "kiali bridge endpoint is populated"
  else
    warn "kiali bridge endpoint never populated; kiali tab may 503 briefly"
  fi

  log "Waiting for ingress-nginx to serve the demo hostnames"
  local failures=0
  for entry in "portal.mesh.local /" "argocd.mesh.local /" "kiali.mesh.local /kiali/" "grafana.mesh.local /login"; do
    local hostname path
    hostname="${entry%% *}"
    path="${entry#* }"
    if wait_for_ingress "${hostname}" "${path}"; then
      log "${hostname}${path} is reachable through ingress"
    else
      warn "${hostname}${path} did not become reachable through http://127.0.0.1${path}"
      failures=$((failures + 1))
    fi
  done

  hosts_add
  printf '%s\n' "enabled" >"${DEMO_DIR}/enabled"

  if [[ "${failures}" -gt 0 ]]; then
    die "${failures}/4 demo URLs are not yet reachable. Re-run \`make demo\` or inspect \`make status\`."
  fi
}

stop_links() {
  hosts_remove
  rm -f "${DEMO_DIR}/enabled"
}

case "${1:-}" in
  start)
    start_links
    ;;
  stop)
    stop_links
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
