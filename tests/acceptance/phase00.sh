#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"

required_paths=(
  Makefile
  README.md
  docs/architecture.md
  docs/demo-script.md
  docs/runbook.md
  docs/build-log/phase00.md
  docs/decisions
  infra/kind/mgmt.yaml
  infra/kind/east.yaml
  infra/kind/west.yaml
  infra/metallb
  infra/gitea
  infra/bootstrap
  infra/lib
  gitops/argocd/appsets
  gitops/platform
  gitops/apps/east
  gitops/apps/west
  gitops/mesh-policies/east
  gitops/mesh-policies/west
  portal/api/app/routers
  portal/api/app/yaml_templates
  portal/api/tests
  portal/web/src
  apps/checkout
  apps/pricing
  apps/inventory
  demos
  tests/smoke.sh
  tests/e2e
)

targets=(
  doctor
  up
  demo
  status
  pause
  resume
  reset-demo
  down
  nuke
  demo-zero-trust
  demo-failover
  demo-shift-90-10
  demo-shift-50-50
  demo-shift-0-100
  demo-call-trace
  smoke
)

for path in "${required_paths[@]}"; do
  if [[ ! -e "${path}" ]]; then
    printf 'FAIL missing required path: %s\n' "${path}" >&2
    exit 1
  fi
done

help_output="$(make help)"
for target in "${targets[@]}" acceptance-phase00 help; do
  if ! grep -qE "^[[:space:]]*${target}[[:space:]]" <<<"${help_output}"; then
    printf 'FAIL make help did not list target: %s\n' "${target}" >&2
    exit 1
  fi
done

if command -v tree >/dev/null 2>&1; then
  tree -L 2 .
else
  find . -maxdepth 2 -print | sort
fi

printf 'PASS phase00 scaffold acceptance\n'
