#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

for command_name in docker jq kubectl; do
  federation_require_cmd "${command_name}"
done
[[ "${P5_ALLOW_DIRECT_DIAGNOSTIC:-}" == 'I-understand-this-is-not-final-evidence' ]] || \
  federation_die 'direct rollback is diagnostic only; final rollback must remove resources through runtime Git and Argo CD'
federation_ensure_docker_running

p5_root="${ROOT_DIR}/gitops/federation/federation/b01-to-b02"
export P5_ALLOW_DIRECT_DIAGNOSTIC
"${ROOT_DIR}/infra/bootstrap/federation/55-exact-authorization-revoke.sh"

for cluster in b01-a b01-b; do
  federation_wait_for_target_conformance "${cluster}" 30 || federation_die "${cluster} is not an exact conforming target"
  context="kind-${cluster}"
  federation_log "Removing only P5 callers and additive routes from ${cluster}"
  kubectl --context "${context}" delete -f "${p5_root}/b01-negative-callers/${cluster}.yaml" --ignore-not-found >/dev/null
done
for cluster in b02-a b02-b; do
  federation_wait_for_target_conformance "${cluster}" 30 || federation_die "${cluster} is not an exact conforming target"
  context="kind-${cluster}"
  federation_log "Removing only the P5 negative destination and its deny from ${cluster}"
  kubectl --context "${context}" delete -f "${p5_root}/b02-authorization/pricing-negative-default-deny.yaml" --ignore-not-found >/dev/null
  kubectl --context "${context}" delete -f "${p5_root}/b02-negative-destination/${cluster}.yaml" --ignore-not-found >/dev/null
done

for cluster in b01-a b01-b; do
  for _ in $(seq 1 120); do
    [[ -z "$(kubectl --context "kind-${cluster}" get namespace checkout-wrong --ignore-not-found -o name)" ]] && break
    sleep 1
  done
done
for cluster in b02-a b02-b; do
  for _ in $(seq 1 120); do
    [[ -z "$(kubectl --context "kind-${cluster}" get namespace pricing-negative --ignore-not-found -o name)" ]] && break
    sleep 1
  done
done

for source in b01-a b01-b; do
  context="kind-${source}"
  [[ -z "$(kubectl --context "${context}" get namespace checkout-wrong --ignore-not-found -o name)" ]] || \
    federation_die "${source} P5 wrong-caller namespace remains"
  for owner in b02-a b02-b; do
    host="$(federation_p3_service_host "${owner}")"
    kubectl --context "${context}" -n checkout get serviceentry "${host%%.*}" >/dev/null 2>&1 || \
      federation_die "${source} P3 import ${host} was not retained"
  done
done
for cluster in b02-a b02-b; do
  context="kind-${cluster}"
  [[ -z "$(kubectl --context "${context}" get namespace pricing-negative --ignore-not-found -o name)" ]] || \
    federation_die "${cluster} P5 negative-destination namespace remains"
  names="$(kubectl --context "${context}" get authorizationpolicy -A -o json | \
    jq -r '[.items[] | .metadata.namespace + "/" + .metadata.name] | sort | join(" ")')"
  [[ "${names}" == 'pricing/pricing-federation-default-deny' ]] || \
    federation_die "${cluster} rollback did not retain exactly the P4 default-deny: ${names:-none}"
done

federation_warn 'Direct P5 diagnostic rollback complete; final rollback evidence must come from runtime Git and Argo CD'
