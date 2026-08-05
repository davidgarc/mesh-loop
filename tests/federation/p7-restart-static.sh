#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"

fail() { printf 'FAIL P7 restart static: %s\n' "$*" >&2; exit 1; }

script='tests/federation/p7-restart.sh'
[[ -f "${script}" && ! -L "${script}" ]] || fail 'restart harness is absent or a symlink'
bash -n "${script}" || fail 'restart harness shell syntax failed'

for required in \
  'restart_order=(b01-a b01-b)' \
  'restart proof requires the secure revoked authorization posture' \
  'B01 old root is not retired' \
  'normal workload certificate TTL is not restored' \
  'source worktree is not clean' \
  'docker stop "${container}"' \
  'successful_new_connections=5' \
  'federation_connect_in_domain_networks' \
  'federation_connect_p3_edge_networks' \
  'b01-a-control-plane b01-b-control-plane mgmt-control-plane' \
  'gained direct access to ${owner}' \
  'ISTIO_MULTIROOT_MESH' \
  'PROXY_CONFIG_XDS_AGENT' \
  'istio-system istio-eastwestgateway' \
  'did not become fully available' \
  'did not converge to exactly one Ready pod' \
  'p7-rotation-matrix.sh" post-old-root-removal' \
  'tests/federation/management-gitops.sh' \
  'runtime Git changed after restart proof' \
  'trap recover_stopped_cluster EXIT'; do
  grep -Fq "${required}" "${script}" || fail "restart harness lacks required contract: ${required}"
done

[[ "$(grep -c 'run_full_matrix$' "${script}")" -ge 2 ]] || fail 'restart harness lacks before/after full matrix calls'
if rg -n '(kind delete|kubectl[^\n]*(apply|delete|patch|set env)|helm (install|upgrade|uninstall)|federation_gitops_commit|git (commit|push))' "${script}"; then
  fail 'restart harness contains an unauthorized topology, workload, upgrade, or Git mutation'
fi
grep -Fq 'federation-p7-restart:' Makefile || fail 'Makefile lacks the P7 restart target'
git diff --check -- Makefile tests/federation/p7-restart.sh tests/federation/p7-restart-static.sh || \
  fail 'P7 restart patch has whitespace errors'
printf 'PASS P7 restart static: exact serial source restart; fail-closed preconditions; bounded survivor traffic; scoped network recovery; effective flag, GitOps, and full rotated-root matrix proof; no workload, upgrade, or Git mutation\n'
