#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl
require_cmd curl
require_cmd npm

PORTAL_WEB_PORT="23000"
PORTAL_WEB_URL="http://127.0.0.1:${PORTAL_WEB_PORT}"
PLAYWRIGHT_BROWSERS_PATH="${PLAYWRIGHT_BROWSERS_PATH:-/tmp/mesh-loop-playwright-browsers}"
NPM_CONFIG_CACHE="${NPM_CONFIG_CACHE:-/tmp/mesh-loop-npm-cache}"
export PLAYWRIGHT_BROWSERS_PATH
export NPM_CONFIG_CACHE

cleanup() {
  if [[ -n "${portal_web_pf_pid:-}" ]]; then
    kill "${portal_web_pf_pid}" >/dev/null 2>&1 || true
    wait "${portal_web_pf_pid}" 2>/dev/null || true
  fi
  rm -rf "${portal_web_pf_log:-}" "${portal_web_build_dir:-}" "${playwright_output_dir:-}"
}

wait_for_app() {
  local app="$1"
  local sync_status=""
  local health_status=""

  for _ in {1..180}; do
    sync_status="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" -o jsonpath='{.status.sync.status}' 2>/dev/null || true)"
    health_status="$(kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" -o jsonpath='{.status.health.status}' 2>/dev/null || true)"
    if [[ "${sync_status}" == "Synced" && "${health_status}" == "Healthy" ]]; then
      printf 'PASS Argo CD app %s is Synced and Healthy\n' "${app}"
      return 0
    fi
    sleep 5
  done

  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" describe application "${app}" || true
  printf 'FAIL Argo CD app %s sync=%s health=%s\n' "${app}" "${sync_status:-unset}" "${health_status:-unset}" >&2
  return 1
}

wait_for_http() {
  local url="$1"

  for _ in {1..60}; do
    if curl -fsS "${url}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  return 1
}

trap cleanup EXIT

if [[ ! -d portal/web/node_modules ]]; then
  npm --prefix portal/web ci
fi

portal_web_build_dir="$(mktemp -d -t mesh-loop-phase08-web-build.XXXXXX)"
npm --prefix portal/web run build -- \
  --configLoader runner \
  --outDir "${portal_web_build_dir}" \
  --emptyOutDir true

make up

wait_for_app portal-api
wait_for_app portal-web
kubectl --context kind-mgmt -n portal rollout status deployment/portal-web --timeout=180s

portal_web_pf_log="$(mktemp -t mesh-loop-phase08-web-pf.XXXXXX.log)"
kubectl --context kind-mgmt -n portal port-forward svc/portal-web "${PORTAL_WEB_PORT}:80" >"${portal_web_pf_log}" 2>&1 &
portal_web_pf_pid="$!"

if ! wait_for_http "${PORTAL_WEB_URL}/"; then
  cat "${portal_web_pf_log}" >&2 || true
  printf 'FAIL portal web was not reachable through port-forward\n' >&2
  exit 1
fi
printf 'PASS portal web is reachable through port-forward\n'

if ! wait_for_http "${PORTAL_WEB_URL}/api/healthz"; then
  cat "${portal_web_pf_log}" >&2 || true
  printf 'FAIL portal web could not proxy /api/healthz to portal API\n' >&2
  exit 1
fi
printf 'PASS portal web proxies /api to portal API\n'

npm --prefix portal/web exec -- playwright install chromium
playwright_output_dir="$(mktemp -d -t mesh-loop-phase08-playwright.XXXXXX)"
PORTAL_BASE_URL="${PORTAL_WEB_URL}" npm --prefix portal/web run test:e2e -- \
  --project=chromium \
  --output "${playwright_output_dir}"
printf 'PASS browser onboarded an app through the portal UI\n'

wait_for_app app-east-phase08-ui
kubectl --context kind-east -n phase08-ui rollout status deployment/phase08-ui --timeout=180s

label="$(kubectl --context kind-east get namespace phase08-ui -o jsonpath='{.metadata.labels.istio\.io/dataplane-mode}')"
if [[ "${label}" != "ambient" ]]; then
  printf 'FAIL namespace phase08-ui on east has dataplane label %s\n' "${label:-unset}" >&2
  exit 1
fi
printf 'PASS phase08-ui namespace is ambient-labeled\n'

printf 'PASS phase08 portal frontend acceptance\n'
