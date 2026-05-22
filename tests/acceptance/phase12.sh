#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"

pass() {
  printf 'PASS %s\n' "$*"
}

fail() {
  printf 'FAIL %s\n' "$*" >&2
  exit 1
}

[[ -f docs/authorization-roadmap.md ]] || fail "docs/authorization-roadmap.md is missing"
[[ -f docs/decisions/0007-token-authorization-layers.md ]] ||
  fail "ADR 0007 is missing"

for needle in \
  "east ingress Gateway" \
  "downstream waypoint" \
  "fake GitHub Actions runner" \
  "forwardOriginalToken" \
  "does not implement token exchange" \
  "targetRefs" \
  "GitHub Actions-like OIDC job tokens" \
  "OPA/Rego" \
  "API keys, quotas, monetization"; do
  rg -F "${needle}" docs/authorization-roadmap.md >/dev/null ||
    fail "authorization roadmap does not mention: ${needle}"
done

for needle in \
  "ztunnel enforces ambient mTLS" \
  "ingress Gateway validates external" \
  "Waypoints revalidate forwarded" \
  "Applications keep business/resource authorization" \
  "Phase 15 simulates GitHub Actions OIDC"; do
  rg -F "${needle}" docs/decisions/0007-token-authorization-layers.md >/dev/null ||
    fail "ADR 0007 does not mention: ${needle}"
done

pass "phase12 authorization architecture baseline"
