#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"

fail() {
  printf 'FAIL P6 static: %s\n' "$*" >&2
  exit 1
}

baseline='2228362abe9a8c14995b299fffe6e5f58bae6c56'
git diff --quiet "${baseline}" -- portal/api portal/web || \
  fail 'immutable legacy portal trees changed'
[[ -f portal/federation-api/portal_api/main.py ]] || fail 'standalone federation API is absent'
[[ -f portal/federation-web/src/federation/FederationEvidenceScreen.tsx ]] || \
  fail 'standalone federation evidence console is absent'

api_root='portal/federation-api'
web_root='portal/federation-web'
manifest='gitops/federation/platform/mgmt/portal.yaml'
grep -Fq 'app.include_router(federation.router)' "${api_root}/portal_api/main.py" || \
  fail 'standalone API does not expose the federation router'
if rg -n 'portal_api\.(db|models|templates)|access_requests|apps\.router|catalog\.router' "${api_root}/portal_api"; then
  fail 'standalone federation API imports legacy portal behavior'
fi
grep -Fq 'b01.mesh.local/ns/checkout/sa/checkout' \
  "${api_root}/portal_api/federation_manifests.py" || fail 'exact scheme-less Istio principal is absent'
if grep -Fq 'spiffe://b01.mesh.local/ns/checkout/sa/checkout' \
  "${api_root}/portal_api/federation_manifests.py"; then
  fail 'federation policy would compile a doubled spiffe scheme'
fi
grep -Fq 'spiffe://b01.mesh.local/ns/checkout/sa/checkout' \
  "${api_root}/portal_api/federation_topology.py" || fail 'full source SPIFFE model is absent'
grep -Fq 'spiffe://b02.mesh.local/ns/pricing/sa/pricing' \
  "${api_root}/portal_api/federation_topology.py" || fail 'full destination SPIFFE model is absent'

for application in federation-b01-a federation-b01-b federation-b02-a federation-b02-b; do
  grep -Fq "${application}" "${manifest}" || fail "${application} is absent from scoped portal RBAC"
done
if rg -n 'resources:.*secrets|cluster-admin|verbs:.*(create|update|patch|delete|\*)' "${manifest}"; then
  fail 'portal Kubernetes RBAC exceeds exact read-only Application/evidence access'
fi
grep -Fq 'resourceNames: ["federation-effective-evidence"]' "${manifest}" || \
  fail 'evidence ConfigMap read is not resource-name scoped'
grep -Fq 'automountServiceAccountToken: false' "${manifest}" || \
  fail 'portal web unexpectedly mounts a Kubernetes token'
if rg -n -- '-----BEGIN ([A-Z]+ )?PRIVATE KEY-----' \
  "${api_root}" "${web_root}" "${manifest}"; then
  fail 'portal source contains private key material'
fi
if rg -n '^kind: Secret$|trustDomainAliases:|client-key-data:|client-certificate-data:' "${manifest}"; then
  fail 'portal deployment contains a Secret object, credential data, or trust alias'
fi

grep -Fq '503 → 403 → 200 → 403 → 403' \
  "${web_root}/src/federation/FederationEvidenceScreen.tsx" || \
  fail 'guided evidence sequence is absent from the console'
grep -Fq 'Desired' "${web_root}/src/federation/FederationEvidenceScreen.tsx" || fail 'desired state panel is absent'
grep -Fq 'Reconciled' "${web_root}/src/federation/FederationEvidenceScreen.tsx" || fail 'reconciled state panel is absent'
grep -Fq 'Effective' "${web_root}/src/federation/FederationEvidenceScreen.tsx" || fail 'effective state panel is absent'
if rg -n 'fetch\([^)]*\{[^}]*(POST|PUT|PATCH|DELETE)|/federation/actions/' "${web_root}/src"; then
  fail 'read-only evidence console contains a mutation path'
fi
grep -Fq 'Control-plane only — not traffic proof' \
  "${web_root}/src/federation/FederationEvidenceScreen.tsx" || \
  fail 'Argo reconciliation is not explicitly separated from traffic proof'

printf 'PASS P6 static: standalone additive portal; immutable ambient baseline; exact domain/workload/trust/grant/evidence models; read-only mgmt RBAC and evidence console\n'
