#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

for command_name in docker jq kubectl; do federation_require_cmd "${command_name}"; done
[[ "${P5_ALLOW_DIRECT_DIAGNOSTIC:-}" == 'I-understand-this-is-not-final-evidence' ]] || \
  federation_die 'direct grant is diagnostic only; use runtime Git plus Argo CD for final evidence'
federation_ensure_docker_running
grant="${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b02-authorization/pricing-exact-allow.yaml"
principal='spiffe://b01.mesh.local/ns/checkout/sa/checkout'
istioctl="$(federation_istioctl)"

for cluster in b02-a b02-b; do
  federation_wait_for_target_conformance "${cluster}" 30 || federation_die "${cluster} is not an exact conforming target"
  names="$(kubectl --context "kind-${cluster}" get authorizationpolicy -A -o json | jq -r '[.items[] | .metadata.namespace + "/" + .metadata.name] | sort | join(" ")')"
  case "${names}" in
    'pricing-negative/pricing-negative-federation-default-deny pricing/pricing-federation-default-deny' | \
    'pricing-negative/pricing-negative-federation-default-deny pricing/pricing-allow-exact-b01-checkout pricing/pricing-federation-default-deny') ;;
    *) federation_die "${cluster} P5 fixtures or exact policy inventory are not ready: ${names:-none}" ;;
  esac
  kubectl --context "kind-${cluster}" -n pricing-negative rollout status deployment/pricing-negative --timeout=1s >/dev/null || \
    federation_die "${cluster} negative destination is not ready"
  if kubectl --context "kind-${cluster}" -n pricing get authorizationpolicy pricing-allow-exact-b01-checkout >/dev/null 2>&1; then
    current="$(kubectl --context "kind-${cluster}" -n pricing get authorizationpolicy pricing-allow-exact-b01-checkout -o json)"
    jq -e --arg p "${principal}" '.spec.action == "ALLOW" and .spec.selector.matchLabels == {"app":"pricing"} and .spec.rules == [{"from":[{"source":{"principals":[$p]}}]}]' \
      >/dev/null <<<"${current}" || federation_die "${cluster} existing named P5 grant is not exact"
  fi
  kubectl --context "kind-${cluster}" apply -f "${grant}" >/dev/null
done
for cluster in b02-a b02-b; do
  pod="$(kubectl --context "kind-${cluster}" -n pricing get pod -l app=pricing -o jsonpath='{.items[0].metadata.name}')"
  effective='false'
  for _ in $(seq 1 120); do
    listener="$("${istioctl}" --context "kind-${cluster}" proxy-config listener "${pod}.pricing" --port 15006 -o json 2>/dev/null || true)"
    if grep -Fq "${principal}" <<<"${listener}"; then effective='true'; break; fi
    sleep 2
  done
  [[ "${effective}" == 'true' ]] || federation_die "${cluster} direct diagnostic grant did not become effective"
done
federation_warn 'Direct P5 grant applied for diagnostics only; this is not admissible final Git/Argo evidence'
