#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

failures=0

check_cmd() {
  local cmd="$1"
  local label="$2"

  if command -v "${cmd}" >/dev/null 2>&1; then
    printf 'PASS %-18s %s\n' "${label}" "$("${cmd}" --version 2>/dev/null | head -n 1 || command -v "${cmd}")"
  else
    printf 'FAIL %-18s missing\n' "${label}"
    failures=$((failures + 1))
  fi
}

check_docker() {
  if docker info >/dev/null 2>&1; then
    printf 'PASS %-18s reachable\n' "Docker daemon"
  else
    printf 'FAIL %-18s not reachable\n' "Docker daemon"
    failures=$((failures + 1))
  fi
}

check_port_free() {
  local port="$1"
  local label="$2"
  local owner_command

  if ! lsof -nP -iTCP:"${port}" -sTCP:LISTEN >/dev/null 2>&1; then
    printf 'PASS %-18s free\n' "${label}"
    return
  fi

  owner_command="$(lsof -nP -iTCP:"${port}" -sTCP:LISTEN 2>/dev/null | awk 'NR==2 {print $1}' || true)"
  case "${owner_command}" in
    com.docke*|docker*|vpnkit*)
      printf 'PASS %-18s held by Docker (mgmt extraPortMappings)\n' "${label}"
      ;;
    *)
      printf 'FAIL %-18s in use by %s\n' "${label}" "${owner_command:-unknown}"
      failures=$((failures + 1))
      ;;
  esac
}

printf '%s\n' "mesh-loop pre-flight"
check_cmd docker "Docker CLI"
check_cmd kind "Kind"
check_cmd kubectl "kubectl"
check_cmd curl "curl"
check_cmd git "git"
check_cmd openssl "OpenSSL"
check_cmd python3 "Python 3"
check_docker
check_port_free 80 "Host port 80"
check_port_free 443 "Host port 443"

if [[ "${failures}" -gt 0 ]]; then
  exit 1
fi
