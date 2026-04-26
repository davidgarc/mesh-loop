#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

log "Running pre-flight checks"
"${ROOT_DIR}/infra/bootstrap/doctor.sh"

log "Reconciling platform before starting demo links"
make up

"${ROOT_DIR}/infra/bootstrap/demo-links.sh" start

cat <<'TEXT'

mesh-loop demo URLs:
  Portal:  http://portal.mesh.local:23000/  (localhost: http://127.0.0.1:23000/)
  Argo CD: http://argocd.mesh.local:23080/  (localhost: http://127.0.0.1:23080/)
  Kiali:   http://kiali.mesh.local:20001/kiali/  (localhost: http://127.0.0.1:20001/kiali/)
  Grafana: http://grafana.mesh.local:23001/  (localhost: http://127.0.0.1:23001/)

Runbook:
  Follow docs/demo-script.md scene by scene.
  Grafana admin password: mesh-loop-demo
TEXT
