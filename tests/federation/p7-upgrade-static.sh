#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
planner="${ROOT_DIR}/infra/bootstrap/federation/61-upgrade.sh"
runner="${ROOT_DIR}/infra/bootstrap/federation/62-upgrade-canary.sh"
matrix="${ROOT_DIR}/tests/federation/p7-upgrade-matrix.sh"

fail() { printf 'FAIL P7 upgrade static: %s\n' "$*" >&2; exit 1; }

[[ -f "${planner}" ]] || fail '61-upgrade.sh is absent'
[[ -f "${runner}" && ! -L "${runner}" ]] || fail '62-upgrade-canary.sh is absent or a symlink'
[[ -f "${matrix}" && ! -L "${matrix}" ]] || fail 'upgrade matrix is absent or a symlink'
bash -n "${planner}" || fail 'planner has invalid Bash syntax'
bash -n "${runner}" || fail 'live runner has invalid Bash syntax'
bash -n "${matrix}" || fail 'upgrade matrix has invalid Bash syntax'
bash -n "${BASH_SOURCE[0]}" || fail 'static test has invalid Bash syntax'

validate_output="$("${planner}" validate)" || fail 'source validation failed'
grep -Fq 'PASS P7 upgrade source validation' <<<"${validate_output}" || fail 'validation lacks a bounded PASS'

plan_output="$("${planner}" plan)" || fail 'plan rendering failed'
for literal in \
  'P7 UPGRADE REHEARSAL PLAN — INERT OPERATOR DATA, NOT EXECUTED' \
  'Adjacent Istio: 1.29.6' \
  'Pinned/final Istio: 1.30.3' \
  'Excluded: Istio 1.31' \
  'Source-only recovery: restart full nodes b01-a then b01-b' \
  'Canary b01-a only' \
  'Canary b02-a only' \
  'stage an exact, run-owned' \
  'endpointz reports the b01.mesh.local peer service account' \
  'Forward b01-a to pinned 1.30.3' \
  'Forward b02-a to pinned 1.30.3' \
  'existing gateway Helm release is switched in' \
  'Service UID, ClusterIP, and LoadBalancer IP may not change' \
  'Execution boundary' \
  'Rollback commands (data only' \
  'ISTIO_MULTIROOT_MESH=true' \
  'PROXY_CONFIG_XDS_AGENT=true' \
  'MeshConfig.caCertificates' \
  'trustDomainAliases is absent' \
  'SDS has exactly' \
  'exact SNI' \
  'exact B02 SAN' \
  'inbound 15006 trust matchers and RBAC' \
  'DownstreamTlsContext' \
  'full matrix'; do
  grep -Fq "${literal}" <<<"${plan_output}" || fail "plan omits: ${literal}"
done

for required in \
  "approval_contract='I-approve-live-p7-mixed-version-canary-20260804'" \
  'canary_order=(b01-a b02-a)' \
  'render_effective_mesh_overlay' \
  'istiod-${adjacent_revision}.istio-system.svc:15012' \
  'expected_pinned_sha' \
  'chart metadata does not match' \
  'assert_service_stable' \
  'stage_peer_mesh_config' \
  'remove_peer_mesh_config' \
  'mesh-loop.dev/p7-upgrade-peer-mesh' \
  'assert_remote_secret_annotations_safe' \
  'assert_canary_resources_absent' \
  'adjacent Istiod Helm uninstall failed' \
  'install_canary b01-a' \
  "run_matrix 'b01-a'" \
  'install_canary b02-a' \
  "run_matrix 'b01-a b02-a'" \
  'restore_cluster b01-a' \
  "run_matrix 'b02-a'" \
  'restore_cluster b02-a' \
  'rollback_on_error' \
  'recovered-after-failure' \
  'P7_ACTIVE_CANARIES' \
  'assert_xds_association' \
  'assert_remote_endpoint_identity' \
  'x internal-debug endpointz' \
  'proxy-status' \
  'default-deny=effective' \
  'probe-bound B02 destination-sidecar route evidence' \
  'PASS P7 live upgrade'; do
  grep -Fq "${required}" "${runner}" "${matrix}" || fail "operational contract omits: ${required}"
done

set +e
approval_refusal="$(${runner} rehearse 2>&1)"
approval_status=$?
set -e
[[ "${approval_status}" == 65 ]] || fail 'live rehearsal without approval was not refused with status 65'
grep -Fq 'explicit approval token is absent' <<<"${approval_refusal}" || fail 'approval refusal is not explicit'

if rg -n '^[[:space:]]*(docker|kind)([[:space:]]|$)|kubectl[^\n]*(apply|patch|set env)|git[[:space:]]+(commit|push)|helm[[:space:]]+install[[:space:]]+istio-base' "${runner}"; then
  fail 'live runner contains an out-of-scope topology, desired-state, or base-CRD mutation'
fi
[[ "$(rg -c 'kubectl[^\n]*delete' "${runner}")" == 1 ]] || \
  fail 'live runner must contain exactly one bounded kubectl deletion for staged peer MeshConfig cleanup'
grep -Fq 'delete configmap "${config_name}" --wait=true' "${runner}" || \
  fail 'live runner deletion is not limited to the exact staged peer MeshConfig'
if rg -n 'cacerts|root-key\.pem|ca-key\.pem|trustDomainAliases|pricing-allow-exact-b01-checkout.*(apply|delete)' "${runner}"; then
  fail 'live runner can mutate issuer material, trust aliases, or workload authorization'
fi

[[ "$(rg -c '^  1\.(29\.6|30\.3) (linux|osx)-(amd64|arm64)' <<<"${plan_output}")" == 8 ]] || fail 'plan does not expose all eight immutable archive hashes'
grep -Fq "P7_CANARY_ORDER='b01-a b02-a'" "${planner}" || fail 'canary order is not exact'
grep -Fq "P7_SOURCE_RESTART_ORDER='b01-a b01-b'" "${planner}" || fail 'source restart order is not exact'

for url in \
  'https://istio.io/latest/news/releases/1.29.x/announcing-1.29/' \
  'https://istio.io/latest/news/releases/1.30.x/announcing-1.30/' \
  'https://istio.io/latest/news/releases/1.29.x/announcing-1.29.6/' \
  'https://istio.io/latest/docs/setup/upgrade/canary/' \
  'https://istio.io/latest/docs/setup/additional-setup/compatibility-versions/' \
  'https://istio.io/latest/docs/reference/config/istio.mesh.v1alpha1/'; do
  grep -Fq "${url}" "${planner}" || fail "official source URL is absent: ${url}"
done

# Refusal is executable proof that the planner has no operational entry point.
for forbidden_mode in rehearse restore restart-source-recovery apply execute; do
  set +e
  refused_output="$("${planner}" "${forbidden_mode}" 2>&1)"
  refused_status=$?
  set -e
  [[ "${refused_status}" == 64 ]] || fail "${forbidden_mode} was not refused with status 64"
  grep -Fq 'operational mode' <<<"${refused_output}" || fail "${forbidden_mode} refusal is not explicit"
done

set +e
noarg_output="$("${planner}" 2>&1)"
noarg_status=$?
set -e
[[ "${noarg_status}" == 2 ]] || fail 'missing explicit mode does not fail closed'
grep -Fq 'usage:' <<<"${noarg_output}" || fail 'missing-mode refusal lacks usage'

# No live mutation binary may appear as an executable shell statement. The
# uppercase templates inside the quoted plan are inert data by construction.
if rg -n '^[[:space:]]*(docker|helm|kind|kubectl)([[:space:]]|$)' "${planner}"; then
  fail 'planner contains a live cluster command path'
fi
if rg -n '(^|[;&|][[:space:]]*)(docker|helm|kind|kubectl)([[:space:]]|$)' "${planner}"; then
  fail 'planner contains an indirect live cluster command path'
fi

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck "${planner}" "${runner}" "${matrix}" "${BASH_SOURCE[0]}" || fail 'shellcheck failed'
fi

git diff --check -- "${planner}" "${runner}" "${matrix}" Makefile tests/federation/static.sh || fail 'P7 upgrade patch has whitespace errors'
printf 'PASS P7 upgrade static: inert planner plus approval-gated runner; exact archive hashes; effective-MeshConfig preservation; stable gateway Service; serial canaries; version/security matrices; automatic rollback; and final 1.30.3 restoration\n'
