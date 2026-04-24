#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl
require_cmd curl

PORTAL_PORT="28080"
PORTAL_URL="http://127.0.0.1:${PORTAL_PORT}"
APP_NAME="phase07-demo"
APP_PATH="apps/east/${APP_NAME}/app.yaml"

cleanup() {
  if [[ -n "${portal_pf_pid:-}" ]]; then
    kill "${portal_pf_pid}" >/dev/null 2>&1 || true
    wait "${portal_pf_pid}" 2>/dev/null || true
  fi
  if [[ -n "${gitea_pf_pid:-}" ]]; then
    kill "${gitea_pf_pid}" >/dev/null 2>&1 || true
    wait "${gitea_pf_pid}" 2>/dev/null || true
  fi
  rm -f "${payload_file:-}" "${post_response:-}" "${list_response:-}" "${gitea_response:-}" \
    "${portal_pf_log:-}" "${gitea_pf_log:-}"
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

make up

wait_for_app portal-api
kubectl --context kind-mgmt -n portal rollout status deployment/portal-api --timeout=180s

if ! kubectl --context kind-mgmt -n portal get secret portal-gitea-token \
  -o jsonpath='{.data.GITEA_TOKEN}' | grep -q .; then
  printf 'FAIL portal-gitea-token Secret is missing GITEA_TOKEN\n' >&2
  exit 1
fi
printf 'PASS portal Gitea token Secret is present\n'

portal_pf_log="$(mktemp -t mesh-loop-phase07-portal-pf.XXXXXX.log)"
kubectl --context kind-mgmt -n portal port-forward svc/portal-api "${PORTAL_PORT}:80" >"${portal_pf_log}" 2>&1 &
portal_pf_pid="$!"

if ! wait_for_http "${PORTAL_URL}/healthz"; then
  cat "${portal_pf_log}" >&2 || true
  printf 'FAIL portal API was not reachable through port-forward\n' >&2
  exit 1
fi
printf 'PASS portal API health endpoint is reachable\n'

payload_file="$(mktemp -t mesh-loop-phase07-payload.XXXXXX.json)"
post_response="$(mktemp -t mesh-loop-phase07-post.XXXXXX.json)"
list_response="$(mktemp -t mesh-loop-phase07-list.XXXXXX.json)"
gitea_response="$(mktemp -t mesh-loop-phase07-gitea.XXXXXX.json)"

cat >"${payload_file}" <<JSON
{
  "name": "${APP_NAME}",
  "owner": "team-commerce",
  "namespace": "${APP_NAME}",
  "cluster": "east",
  "image": "mesh-loop/pricing:${SAMPLE_APP_VERSION}",
  "port": 8080,
  "replicas": 1
}
JSON

curl -fsS \
  -X POST \
  -H 'Content-Type: application/json' \
  -H 'X-Persona: team-commerce' \
  --data @"${payload_file}" \
  "${PORTAL_URL}/apps" >"${post_response}"

grep -q "\"name\":\"${APP_NAME}\"" "${post_response}"
grep -q "\"path\":\"${APP_PATH}\"" "${post_response}"
grep -q '"diff":"' "${post_response}"
printf 'PASS POST /apps onboarded %s and returned a diff\n' "${APP_NAME}"

curl -fsS "${PORTAL_URL}/apps" >"${list_response}"
grep -q "\"name\":\"${APP_NAME}\"" "${list_response}"
grep -q "\"git_path\":\"${APP_PATH}\"" "${list_response}"
printf 'PASS GET /apps lists %s\n' "${APP_NAME}"

gitea_pf_log="$(mktemp -t mesh-loop-phase07-gitea-pf.XXXXXX.log)"
gitea_pf_pid="$(start_gitea_port_forward "${gitea_pf_log}")"
wait_for_gitea_http

gitea_api GET "/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${APP_PATH}?ref=main" \
  >"${gitea_response}"
grep -q "\"path\":\"${APP_PATH}\"" "${gitea_response}"
printf 'PASS portal committed %s to Gitea\n' "${APP_PATH}"

printf 'PASS phase07 portal backend acceptance\n'
