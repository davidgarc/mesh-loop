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

log "Demo platform is ready"
