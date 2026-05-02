#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase1_cmds
ensure_docker_running

if ! kind_cluster_exists mgmt; then
  die "Kind cluster mgmt does not exist. Run \`make up\` first."
fi

argocd_password="$(argocd_admin_password 2>/dev/null || true)"
if [[ -z "${argocd_password}" ]]; then
  argocd_password="<unavailable - run make up>"
fi

KIALI_GRAPH="http://kiali.mesh.local/kiali/console/graph/namespaces?namespaces=checkout%2Cpricing%2Cinventory%2Ctraffic-gen&duration=300&graphType=workload&injectServiceNodes=true&clusters=east%2Cwest&edges=trafficDistribution&refreshInterval=10000"
GRAFANA_DASH="http://grafana.mesh.local/d/mesh-loop-cross-cluster-traffic"

cat <<TEXT

mesh-loop demo URLs:
  Portal:  http://portal.mesh.local/
  Argo CD: http://argocd.mesh.local/         (lands on Applications list)
  Kiali:   ${KIALI_GRAPH}
           (or http://kiali.mesh.local/kiali/ for the default landing)
  Grafana: ${GRAFANA_DASH}
           (or http://grafana.mesh.local/ for the dashboard list)

Credentials:
  Argo CD username: admin
  Argo CD password: ${argocd_password}
  Grafana username: admin
  Grafana password: mesh-loop-demo
TEXT
