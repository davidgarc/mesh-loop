#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"

MESH_LOOP_SKIP_UP="${MESH_LOOP_SKIP_UP:-0}" make demo-jwt-scope

