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

printf '%s\n' "Phase 5 pre-flight"
check_cmd docker "Docker CLI"
check_cmd kind "Kind"
check_cmd kubectl "kubectl"
check_cmd curl "curl"
check_cmd git "git"
check_cmd openssl "OpenSSL"
check_docker

if [[ "${failures}" -gt 0 ]]; then
  exit 1
fi
