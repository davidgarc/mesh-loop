#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"
BASE_SHA='39a6a0845d16d84bc1237571792922647115404f'
P0_P4_HARDENING_SHA='34cd7e7b64248c565bc2cce5d80f3c5f18372b44'
p5_root='gitops/federation/federation/b01-to-b02'
grant="${p5_root}/b02-authorization/pricing-exact-allow.yaml"
negative_deny="${p5_root}/b02-authorization/pricing-negative-default-deny.yaml"
principal='b01.mesh.local/ns/checkout/sa/checkout'

fail() { printf 'FAIL P5 static: %s\n' "$*" >&2; exit 1; }
for command_name in git jq rg yq; do command -v "${command_name}" >/dev/null 2>&1 || fail "missing ${command_name}"; done

# P5 is additive. Every accepted P0-P4 file in the touched product trees is
# byte-identical, except the P4 static runner which is extended to discover P5.
# Seven P0-P4 files were later changed by accepted P7 lifecycle safety work:
# retired-demo isolation, exact ownership, canary hardening, and stable
# post-restart generation proof. Freeze those exact files at the reviewed P7
# hardening revision without moving the original P0-P4 baseline.
while IFS= read -r path; do
  expected_sha="${BASE_SHA}"
  [[ "${path}" == 'tests/federation/static.sh' ]] && continue
  case "${path}" in
    infra/bootstrap/federation/00-preflight.sh | \
    infra/bootstrap/federation/40-in-domain-remote-secrets.sh | \
    infra/bootstrap/federation/common.sh | \
    infra/bootstrap/federation/down.sh | \
    tests/federation/cleanup.sh | \
    tests/federation/in-domain-multicluster.sh | \
    tests/federation/topology.sh)
      expected_sha="${P0_P4_HARDENING_SHA}"
      ;;
  esac
  [[ -f "${path}" ]] || fail "accepted file disappeared: ${path}"
  [[ "$(git hash-object "${path}")" == "$(git rev-parse "${expected_sha}:${path}")" ]] || fail "accepted P0-P4 file changed: ${path}"
done < <(git ls-tree -r --name-only "${BASE_SHA}" -- infra/bootstrap/federation gitops/federation tests/federation)

[[ "$(rg --files "${p5_root}/b01-negative-callers" -g '*.yaml' | sort | tr '\n' ' ')" == \
  "${p5_root}/b01-negative-callers/b01-a.yaml ${p5_root}/b01-negative-callers/b01-b.yaml " ]] || fail 'B01 fixture inventory drifted'
[[ "$(rg --files "${p5_root}/b02-negative-destination" -g '*.yaml' | sort | tr '\n' ' ')" == \
  "${p5_root}/b02-negative-destination/b02-a.yaml ${p5_root}/b02-negative-destination/b02-b.yaml " ]] || fail 'B02 negative-destination inventory drifted'
[[ "$(rg --files "${p5_root}/b02-authorization" -g '*.yaml' | sort | tr '\n' ' ')" == \
  "${grant} ${negative_deny} " ]] || fail 'B02 authorization inventory drifted'

yq eval -o=json '.' "${grant}" | jq -e --arg p "${principal}" '
  .apiVersion == "security.istio.io/v1" and .kind == "AuthorizationPolicy" and
  .metadata.name == "pricing-allow-exact-b01-checkout" and .metadata.namespace == "pricing" and
  .metadata.labels["mesh-loop.dev/work-package"] == "p5" and
  .metadata.labels["mesh-loop.dev/owner"] == "b02" and
  .spec.action == "ALLOW" and .spec.selector.matchLabels == {"app":"pricing"} and
  .spec.rules == [{"from":[{"source":{"principals":[$p]}}]}] and
  ((.spec | keys | sort) == ["action","rules","selector"])
' >/dev/null || fail 'exact pricing grant is broadened or malformed'
yq eval -o=json '.' "${negative_deny}" | jq -e '
  .kind == "AuthorizationPolicy" and .metadata.name == "pricing-negative-federation-default-deny" and
  .metadata.namespace == "pricing-negative" and .metadata.labels["mesh-loop.dev/owner"] == "b02" and
  .spec.action == "ALLOW" and .spec.selector.matchLabels == {"app":"pricing-negative"} and
  ((.spec.rules // []) | length == 0) and ((.spec | keys | sort) == ["action","selector"])
' >/dev/null || fail 'negative destination is not protected by exact empty ALLOW'
[[ "$(rg -l '^kind: AuthorizationPolicy$' "${p5_root}" -g '*.yaml' | sort | tr '\n' ' ')" == \
  "${p5_root}/b02-authentication/pricing-default-deny.yaml ${grant} ${negative_deny} " ]] || fail 'authorization exists outside the three B02-owned declarations'
[[ "$(rg -o -F "${principal}" "${p5_root}" -g '*.yaml' | wc -l | tr -d ' ')" == '1' ]] || fail 'exact principal appears outside its one grant'
if rg -n '(principals:.*\*|- \*|prefix:|suffix:|namespaces:|serviceAccounts:|notPrincipals:)' "${grant}"; then fail 'grant contains wildcard or broader identity matcher'; fi

for cluster in b01-a b01-b; do
  manifest="${p5_root}/b01-negative-callers/${cluster}.yaml"
  [[ "$(yq eval-all '[select(.kind == "ServiceAccount") | .metadata.namespace + "/" + .metadata.name] | sort | join(" ")' "${manifest}")" == \
    'checkout-wrong/checkout-wrong checkout/checkout-sibling' ]] || fail "${cluster} caller identities drifted"
  [[ "$(yq eval 'select(.kind == "Deployment" and .metadata.name == "checkout-sibling-client") | .spec.template.spec.serviceAccountName' "${manifest}")" == 'checkout-sibling' ]] || fail "${cluster} sibling SA drifted"
  [[ "$(yq eval 'select(.kind == "Deployment" and .metadata.name == "checkout-wrong-client") | .spec.template.spec.serviceAccountName' "${manifest}")" == 'checkout-wrong' ]] || fail "${cluster} wrong SA drifted"
  [[ "$(yq eval-all '[select(.kind == "ServiceEntry")] | length' "${manifest}")" == '4' ]] || fail "${cluster} must have four exact additive imports"
  [[ "$(yq eval-all '[select(.kind == "DestinationRule")] | length' "${manifest}")" == '4' ]] || fail "${cluster} must have four exact TLS routes"
  [[ "$(yq eval-all '[select(.kind == "ServiceEntry") | .spec.exportTo | join(" ")] | unique | join(" ")' "${manifest}")" == '.' ]] || fail "${cluster} import escaped its namespace"
  [[ "$(rg -c 'subjectAltNames: \[spiffe://b02\.mesh\.local/ns/pricing/sa/pricing\]' "${manifest}")" == '2' ]] || fail "${cluster} pricing SAN pins drifted"
  [[ "$(rg -c 'subjectAltNames: \[spiffe://b02\.mesh\.local/ns/pricing-negative/sa/pricing-negative\]' "${manifest}")" == '2' ]] || fail "${cluster} negative SAN pins drifted"
  grep -Fq 'pricing-negative-b02-a.pricing-negative.svc.cluster.local' "${manifest}" || fail "${cluster} lacks negative b02-a route"
  grep -Fq 'pricing-negative-b02-b.pricing-negative.svc.cluster.local' "${manifest}" || fail "${cluster} lacks negative b02-b route"
done

for cluster in b02-a b02-b; do
  manifest="${p5_root}/b02-negative-destination/${cluster}.yaml"
  [[ "$(yq eval 'select(.kind == "Namespace") | .metadata.name' "${manifest}")" == 'pricing-negative' ]] || fail "${cluster} negative namespace drifted"
  [[ "$(yq eval 'select(.kind == "ServiceAccount") | .metadata.namespace + "/" + .metadata.name' "${manifest}")" == 'pricing-negative/pricing-negative' ]] || fail "${cluster} negative SA drifted"
  [[ "$(yq eval 'select(.kind == "Deployment") | .spec.template.spec.serviceAccountName' "${manifest}")" == 'pricing-negative' ]] || fail "${cluster} negative workload SA drifted"
  [[ "$(yq eval 'select(.kind == "Deployment") | .spec.template.metadata.labels."mesh-loop.dev/cluster"' "${manifest}")" == "${cluster}" ]] || fail "${cluster} destination marker drifted"
  [[ "$(yq eval-all '[select(.kind == "Service") | .metadata.name] | sort | join(" ")' "${manifest}")" == 'pricing-negative pricing-negative-b02-a pricing-negative-b02-b' ]] || fail "${cluster} endpoint service inventory drifted"
  [[ "$(yq eval 'select(.kind == "PeerAuthentication") | .spec.mtls.mode' "${manifest}")" == 'STRICT' ]] || fail "${cluster} negative destination is not strict mTLS"
  [[ "$(yq eval 'select(.kind == "ConfigMap") | .data.serverSAN' "${manifest}")" == 'spiffe://b02.mesh.local/ns/pricing-negative/sa/pricing-negative' ]] || fail "${cluster} export SAN drifted"
  grep -Fq "host: pricing-negative-${cluster}.pricing-negative.svc.cluster.local" "${manifest}" || fail "${cluster} export host drifted"
  grep -Fq "encodedSNI: outbound_.80_._.pricing-negative-${cluster}.pricing-negative.svc.cluster.local" "${manifest}" || fail "${cluster} export SNI drifted"
done

if rg -n 'b02-to-b01|trustDomainAliases|credentialName:|client-key-data:|client-certificate-data:|BEGIN ([A-Z]+ )?PRIVATE KEY|token:' \
  "${p5_root}/b01-negative-callers" "${p5_root}/b02-negative-destination" "${p5_root}/b02-authorization"; then
  fail 'P5 contains reverse route, alias, explicit credential, or private material'
fi
if rg -n 'spiffe://b01\.mesh\.local' "${p5_root}/b02-negative-destination" "${p5_root}/b01-negative-callers"; then fail 'B01 identity leaked outside exact B02 grant'; fi
if rg -n 'checkout\.checkout|checkout-b01|spiffe://b01' "${p5_root}/b02-negative-destination"; then fail 'B02 declares a reverse route or B01 workload'; fi

for script in infra/bootstrap/federation/54-p5-fixtures.sh infra/bootstrap/federation/55-exact-authorization-diagnostic.sh infra/bootstrap/federation/55-exact-authorization-revoke.sh infra/bootstrap/federation/56-exact-authorization-rollback.sh tests/federation/exact-authorization.sh tests/federation/p5-static.sh; do bash -n "${script}" || fail "shell syntax failed: ${script}"; done
if command -v shellcheck >/dev/null 2>&1; then shellcheck infra/bootstrap/federation/54-p5-fixtures.sh infra/bootstrap/federation/55-exact-authorization-diagnostic.sh infra/bootstrap/federation/55-exact-authorization-revoke.sh infra/bootstrap/federation/56-exact-authorization-rollback.sh tests/federation/exact-authorization.sh tests/federation/p5-static.sh || fail 'shellcheck failed'; fi
grep -Fq 'I-understand-this-is-not-final-evidence' infra/bootstrap/federation/54-p5-fixtures.sh || fail 'direct fixture helper is not diagnostic-gated'
grep -Fq 'I-understand-this-is-not-final-evidence' infra/bootstrap/federation/55-exact-authorization-diagnostic.sh || fail 'direct grant helper is not diagnostic-gated'
grep -Fq 'I-understand-this-is-not-final-evidence' infra/bootstrap/federation/55-exact-authorization-revoke.sh || fail 'direct revoke helper is not diagnostic-gated'
grep -Fq 'I-understand-this-is-not-final-evidence' infra/bootstrap/federation/56-exact-authorization-rollback.sh || fail 'direct rollback helper is not diagnostic-gated'
for mode in fixtures grant revoked; do grep -Fq "${mode}" tests/federation/exact-authorization.sh || fail "read-only acceptance lacks ${mode} mode"; done
if rg -n 'kubectl .* (apply|delete)|54-p5-fixtures|55-exact-authorization|56-exact-authorization' tests/federation/exact-authorization.sh; then fail 'live acceptance mutates state instead of observing Git/Argo reconciliation'; fi

while IFS= read -r manifest; do yq eval '.' "${manifest}" >/dev/null || fail "YAML parse failed: ${manifest}"; done < <(rg --files "${p5_root}" -g '*.yaml' | sort)
git diff --check || fail 'git diff --check failed'
printf 'PASS P5 static: accepted P0-P4 frozen; exact one-principal/one-destination grant; bounded fixtures; Git/Argo-ready read-only G0/G1/G2 proof; deterministic diagnostic helpers\n'
