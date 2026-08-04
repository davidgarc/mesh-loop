#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
planner="${ROOT_DIR}/infra/bootstrap/federation/61-upgrade.sh"

fail() { printf 'FAIL P7 upgrade static: %s\n' "$*" >&2; exit 1; }

[[ -f "${planner}" ]] || fail '61-upgrade.sh is absent'
bash -n "${planner}" || fail 'planner has invalid Bash syntax'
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
  'Forward b01-a to pinned 1.30.3' \
  'Forward b02-a to pinned 1.30.3' \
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
  shellcheck "${planner}" "${BASH_SOURCE[0]}" || fail 'shellcheck failed'
fi

printf 'PASS P7 upgrade static: source-only validation and inert exact plan; eight artifact hashes; support caveat; serial canaries; effective proof matrix; rollback data; and operational refusal\n'
