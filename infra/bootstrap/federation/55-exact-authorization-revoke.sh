#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

for command_name in date docker jq kubectl; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running

[[ "${P5_ALLOW_DIRECT_DIAGNOSTIC:-}" == 'I-understand-this-is-not-final-evidence' ]] || \
  federation_die 'direct revoke is diagnostic only; use runtime Git plus Argo CD for final evidence'

grant="${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b02-authorization/pricing-exact-allow.yaml"
exact_principal='spiffe://b01.mesh.local/ns/checkout/sa/checkout'
istioctl="$(federation_istioctl)"
[[ -x "${istioctl}" ]] || federation_die 'pinned istioctl is absent'

for cluster in b02-a b02-b; do
  federation_wait_for_target_conformance "${cluster}" 30 || \
    federation_die "${cluster} is not an exact conforming federation target; refusing P5 revoke"
  context="kind-${cluster}"
  p4="$(kubectl --context "${context}" -n pricing get authorizationpolicy pricing-federation-default-deny -o json)" || \
    federation_die "${cluster} P4 pricing default-deny is absent"
  jq -e '.spec.action == "ALLOW" and .spec.selector.matchLabels == {"app":"pricing"} and ((.spec.rules // []) | length == 0)' \
    >/dev/null <<<"${p4}" || federation_die "${cluster} P4 pricing default-deny drifted"
  names="$(kubectl --context "${context}" get authorizationpolicy -A -o json | jq -r '[.items[] | .metadata.namespace + "/" + .metadata.name] | sort | join(" ")')"
  case "${names}" in
    'pricing/pricing-federation-default-deny' | \
    'pricing/pricing-allow-exact-b01-checkout pricing/pricing-federation-default-deny' | \
    'pricing-negative/pricing-negative-federation-default-deny pricing/pricing-federation-default-deny' | \
    'pricing-negative/pricing-negative-federation-default-deny pricing/pricing-allow-exact-b01-checkout pricing/pricing-federation-default-deny') ;;
    *) federation_die "${cluster} contains authorization outside the bounded P4/P5 inventory: ${names:-none}" ;;
  esac
  if kubectl --context "${context}" -n pricing get authorizationpolicy pricing-allow-exact-b01-checkout >/dev/null 2>&1; then
    current="$(kubectl --context "${context}" -n pricing get authorizationpolicy pricing-allow-exact-b01-checkout -o json)"
    jq -e --arg p "${exact_principal}" '.spec.action == "ALLOW" and .spec.selector.matchLabels == {"app":"pricing"} and .spec.rules == [{"from":[{"source":{"principals":[$p]}}]}]' \
      >/dev/null <<<"${current}" || federation_die "${cluster} named P5 grant is not the exact revocation target"
  fi
done

started="$(date +%s)"
for cluster in b02-a b02-b; do
  context="kind-${cluster}"
  federation_log "Revoking only the exact P5 pricing grant in ${cluster}"
  kubectl --context "${context}" delete -f "${grant}" --ignore-not-found >/dev/null
done

attempt=0
while [[ "${attempt}" -lt 120 ]]; do
  attempt=$((attempt + 1))
  converged='true'
  for cluster in b02-a b02-b; do
    context="kind-${cluster}"
    pricing="$(kubectl --context "${context}" -n pricing get pod -l app=pricing -o jsonpath='{.items[0].metadata.name}')"
    listener="$("${istioctl}" --context "${context}" proxy-config listener "${pricing}.pricing" --port 15006 -o json 2>/dev/null || true)"
    [[ -n "${listener}" ]] || converged='false'
    grep -Fq "${exact_principal}" <<<"${listener}" && converged='false'
  done
  [[ "${converged}" == 'true' ]] && break
  sleep 2
done
elapsed=$(( $(date +%s) - started ))
[[ "${converged}" == 'true' ]] || federation_die "P5 revoke remained stale after ${attempt} polls/${elapsed}s"

for cluster in b02-a b02-b; do
  names="$(kubectl --context "kind-${cluster}" get authorizationpolicy -A -o json | \
    jq -r '[.items[] | .metadata.namespace + "/" + .metadata.name] | sort | join(" ")')"
  case "${names}" in
    'pricing/pricing-federation-default-deny' | \
    'pricing-negative/pricing-negative-federation-default-deny pricing/pricing-federation-default-deny') ;;
    *) federation_die "${cluster} revoke changed more than the exact grant: ${names:-none}" ;;
  esac
done

federation_warn "Direct P5 diagnostic revoke converged after ${attempt} polls/${elapsed}s; not admissible final Git/Argo evidence"
