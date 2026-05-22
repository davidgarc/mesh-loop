#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_phase3_cmds
require_cmd curl

wait_for_application() {
  local app="$1"
  local sync_status=""
  local health_status=""

  for _ in {1..180}; do
    sync_status="$(
      kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" \
        -o jsonpath='{.status.sync.status}' 2>/dev/null || true
    )"
    health_status="$(
      kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application "${app}" \
        -o jsonpath='{.status.health.status}' 2>/dev/null || true
    )"
    if [[ "${sync_status}" == "Synced" && "${health_status}" == "Healthy" ]]; then
      log "Application ${app} is Synced and Healthy"
      return 0
    fi
    sleep 2
  done

  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" describe application "${app}" || true
  die "application ${app} did not become healthy; sync=${sync_status:-unset} health=${health_status:-unset}"
}

refresh_argocd() {
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" annotate applications.argoproj.io \
    -l app.kubernetes.io/part-of=mesh-loop \
    argocd.argoproj.io/refresh=hard \
    --overwrite >/dev/null || true
  kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" annotate applicationsets.argoproj.io \
    -l app.kubernetes.io/part-of=mesh-loop \
    argocd.argoproj.io/application-set-refresh=true \
    --overwrite >/dev/null || true
}

reset_portal_db() {
  if ! kubectl --context kind-mgmt -n portal get deployment portal-api >/dev/null 2>&1; then
    warn "portal-api deployment is absent; skipping portal DB reset"
    return 0
  fi

  log "Removing portal SQLite database"
  kubectl --context kind-mgmt -n portal exec deployment/portal-api -- \
    sh -c 'rm -f /data/portal.db /data/portal.db-shm /data/portal.db-wal /data/portal.db-journal'

  log "Restarting portal API to recreate scene-zero DB rows"
  kubectl --context kind-mgmt -n portal rollout restart deployment/portal-api >/dev/null
  kubectl --context kind-mgmt -n portal rollout status deployment/portal-api --timeout=180s
}

wait_for_scene_zero() {
  local apps=(
    app-east-authz-system
    app-east-checkout
    app-east-inventory
    app-east-pricing
    app-west-authz-system
    app-west-inventory
    app-west-pricing
    east-traffic-gen
    ingress-nginx
    ingress-routes
    mesh-policy-east-pricing
    mesh-policy-west-pricing
    portal-api
    portal-web
  )
  local unexpected_apps
  local unexpected_policies

  for app in "${apps[@]}"; do
    wait_for_application "${app}"
  done

  unexpected_apps="$(
    kubectl --context kind-mgmt -n "${ARGOCD_NAMESPACE}" get application \
      -l mesh-loop.dev/generated-by=apps-appset \
      -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
      grep -Ev '^app-(east-(authz-system|checkout|inventory|pricing)|west-(authz-system|inventory|pricing))$' || true
  )"
  if [[ -n "${unexpected_apps}" ]]; then
    printf '%s\n' "${unexpected_apps}" >&2
    die "unexpected generated app applications remain after reset"
  fi

  unexpected_policies="$(
    kubectl --context kind-east -n pricing get authorizationpolicy \
      -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
      grep -Ev '^(default-deny|allow-pricing-waypoint|waypoint-default-deny)$' || true
  )"
  if [[ -n "${unexpected_policies}" ]]; then
    printf '%s\n' "${unexpected_policies}" >&2
    die "unexpected east pricing policies remain after reset"
  fi

  unexpected_policies="$(
    kubectl --context kind-west -n pricing get authorizationpolicy \
      -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
      grep -Ev '^(default-deny|allow-pricing-waypoint|waypoint-default-deny)$' || true
  )"
  if [[ -n "${unexpected_policies}" ]]; then
    printf '%s\n' "${unexpected_policies}" >&2
    die "unexpected west pricing policies remain after reset"
  fi

  log "Scene-zero apps and policies are reconciled"
}

export_kind_kubeconfig mgmt

log "Resetting runtime Git to source-controlled scene zero"
"${ROOT_DIR}/infra/bootstrap/35-seed-gitops.sh"

refresh_argocd
reset_portal_db
refresh_argocd
wait_for_scene_zero
ensure_pricing_waypoint_ready east
ensure_pricing_waypoint_ready west

log "Demo state reset complete"
