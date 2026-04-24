#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

"${ROOT_DIR}/infra/bootstrap/down.sh"
printf '%s\n' "mesh-loop: no local mesh-loop images exist in Phase 1."
