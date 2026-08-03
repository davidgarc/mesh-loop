#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

for command_name in docker jq kubectl yq; do federation_require_cmd "${command_name}"; done
[[ "${P5_ALLOW_DIRECT_DIAGNOSTIC:-}" == 'I-understand-this-is-not-final-evidence' ]] || \
  federation_die 'direct fixture apply is bootstrap/diagnostic only; final fixtures must be owned by runtime Git and Argo CD'
federation_ensure_docker_running
p5_root="${ROOT_DIR}/gitops/federation/federation/b01-to-b02"
negative_deny="${p5_root}/b02-authorization/pricing-negative-default-deny.yaml"

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  federation_wait_for_target_conformance "${cluster}" 30 || federation_die "${cluster} is not an exact conforming target"
  context="kind-${cluster}"
  peer="$(federation_cluster_peer "${cluster}")"
  names="$(kubectl --context "${context}" -n istio-system get secrets -l 'istio/multiCluster=true' -o json | jq -r '[.items[].metadata.name] | sort | join(" ")')"
  [[ "${names}" == "istio-remote-secret-${peer}" ]] || federation_die "${cluster} discovery credential graph drifted"
  mesh="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  ! grep -Fq 'trustDomainAliases:' <<<"${mesh}" || federation_die "${cluster} contains a prohibited trust-domain alias"
done
for cluster in b02-a b02-b; do
  context="kind-${cluster}"
  mesh="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  p4="$(kubectl --context "${context}" -n pricing get authorizationpolicy pricing-federation-default-deny -o json)" || federation_die "${cluster} P4 deny is absent"
  jq -e '.spec.action == "ALLOW" and .spec.selector.matchLabels == {"app":"pricing"} and ((.spec.rules // []) | length == 0)' >/dev/null <<<"${p4}" || federation_die "${cluster} P4 deny drifted"
  [[ "$(yq eval '.caCertificates // [] | length' - <<<"${mesh}")" == '1' ]] || federation_die "${cluster} P4 root binding is absent"
  [[ "$(yq eval -r '.caCertificates[0].trustDomains | join(" ")' - <<<"${mesh}")" == "${FEDERATION_B01_TRUST_DOMAIN}" ]] || \
    federation_die "${cluster} P4 root is not bound only to ${FEDERATION_B01_TRUST_DOMAIN}"
  names="$(kubectl --context "${context}" get authorizationpolicy -A -o json | jq -r '[.items[] | .metadata.namespace + "/" + .metadata.name] | sort | join(" ")')"
  case "${names}" in
    'pricing/pricing-federation-default-deny' | \
    'pricing/pricing-allow-exact-b01-checkout pricing/pricing-federation-default-deny' | \
    'pricing-negative/pricing-negative-federation-default-deny pricing/pricing-federation-default-deny' | \
    'pricing-negative/pricing-negative-federation-default-deny pricing/pricing-allow-exact-b01-checkout pricing/pricing-federation-default-deny') ;;
    *) federation_die "${cluster} contains authorization outside the bounded P4/P5 inventory: ${names:-none}" ;;
  esac
done
for cluster in b01-a b01-b; do
  [[ "$(kubectl --context "kind-${cluster}" get authorizationpolicy -A -o json | jq '.items | length')" == '0' ]] || \
    federation_die "${cluster} contains authorization outside B02 ownership"
done

for cluster in b01-a b01-b; do
  federation_log "Applying P5 support fixtures in ${cluster}; no allow is included"
  kubectl --context "kind-${cluster}" apply -f "${p5_root}/b01-negative-callers/${cluster}.yaml" >/dev/null
done
for cluster in b02-a b02-b; do
  manifest="${p5_root}/b02-negative-destination/${cluster}.yaml"
  yq eval 'select(.kind == "Namespace")' "${manifest}" | kubectl --context "kind-${cluster}" apply -f - >/dev/null
  kubectl --context "kind-${cluster}" apply -f "${negative_deny}" >/dev/null
  federation_log "Applying B02-owned P5 negative-destination fixture in ${cluster}; deny precedes workload"
  kubectl --context "kind-${cluster}" apply -f "${manifest}" >/dev/null
done
for cluster in b01-a b01-b; do
  kubectl --context "kind-${cluster}" -n checkout rollout status deployment/checkout-sibling-client --timeout=240s >/dev/null
  kubectl --context "kind-${cluster}" -n checkout-wrong rollout status deployment/checkout-wrong-client --timeout=240s >/dev/null
done
for cluster in b02-a b02-b; do
  kubectl --context "kind-${cluster}" -n pricing-negative rollout status deployment/pricing-negative --timeout=240s >/dev/null
done
federation_warn 'P5 fixtures applied directly for bootstrap/diagnostics; this state is not admissible final Git/Argo evidence'
