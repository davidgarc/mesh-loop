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
grep -Fq 'extra="forbid"' "${api_root}/portal_api/federation_schemas.py" || \
  fail 'federation request schemas do not reject caller-injected approval fields'
if rg -n 'approval: OwnerApproval' "${api_root}/portal_api/federation_schemas.py" | \
  grep -F 'FederationActionRequest'; then
  fail 'federation action request still accepts a caller-asserted approval'
fi
grep -Fq 'HTTPBearer(auto_error=False)' "${api_root}/portal_api/routers/federation.py" || \
  fail 'federation mutation authentication is absent'
grep -Fq 'authenticate_federation_actor' "${api_root}/portal_api/routers/federation.py" || \
  fail 'federation mutation actor is not server-authenticated'
grep -Fq 'approver identities must map one distinct actor to each configured owner' \
  "${api_root}/portal_api/federation_auth.py" || \
  fail 'distinct PKI and B02 owner identities are not enforced'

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
grep -Fq 'name: federation-portal-approvers' "${manifest}" || \
  fail 'runtime-only server-side approver mapping is not injected'

bootstrap='infra/bootstrap/federation/58-portal.sh'
grep -Fq "portal_user='federation-portal'" "${bootstrap}" || \
  fail 'dedicated portal Git identity is absent'
grep -Fq '[[ "${permission}" == '\''write'\'' ]]' "${bootstrap}" || \
  fail 'portal repository permission is not verified as exact write access'
grep -Fq '[[ "${is_admin}" == '\''false'\'' ]]' "${bootstrap}" || \
  fail 'portal Git identity non-admin status is not verified'
grep -Fq 'printf '\''%s'\'' "${pki_approval_token}"' "${bootstrap}" || \
  fail 'approver token hash does not use the newline-stripped bearer value'
if rg -n -- '--username mesh.*federation-portal|generate-access-token.*--username mesh' "${bootstrap}"; then
  fail 'portal PAT is still minted for the administrative mesh identity'
fi

guided='tests/federation/portal-guided.sh'
grep -Fq 'Authorization: Bearer ${token}' "${guided}" || \
  fail 'guided mutations do not authenticate the server-derived actor'
grep -Fq "unauth_status" "${guided}" || \
  fail 'guided proof lacks an unauthenticated-mutation denial'
grep -Fq 'Authorization: Bearer ${pki_approval_token}' "${guided}" || \
  fail 'guided proof lacks the authenticated wrong-owner denial'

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
grep -Fq 'proxy_pass http://portal-api.portal.svc.cluster.local/federation/state;' \
  "${web_root}/nginx.conf" || fail 'deployed web proxy does not target the exact portal API service'
if rg -n 'resolver [0-9]' "${web_root}/nginx.conf"; then
  fail 'deployed web proxy hard-codes a cluster DNS service address'
fi

printf 'PASS P6 static: standalone target portal; retired ambient demo remains out of scope; exact domain/workload/trust/grant/evidence models; read-only mgmt RBAC and evidence console\n'
