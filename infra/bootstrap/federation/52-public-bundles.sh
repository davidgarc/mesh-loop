#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

for command_name in base64 helm jq kubectl openssl rg sed yq; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running

state_dir="$(federation_state_dir)"
pki_dir="${state_dir}/pki"
render_dir="${state_dir}/rendered/p4"
istio_home="$(federation_istio_home)"

fingerprint() {
  openssl x509 -in "$1" -noout -fingerprint -sha256 | sed 's/^[^=]*=//'
}

normalized_fingerprint_from_pem() {
  openssl x509 -noout -fingerprint -sha256 | sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]'
}

validate_public_root() {
  local root="$1"
  local label="$2"
  [[ -f "${root}" && ! -L "${root}" ]] || federation_die "${label} public root is absent or a symlink"
  [[ "$(rg -c -- '-----BEGIN CERTIFICATE-----' "${root}")" == '1' ]] || federation_die "${label} public bundle is not exactly one certificate"
  ! rg -q -- 'PRIVATE KEY|BEGIN X509 CRL' "${root}" || federation_die "${label} public bundle contains non-certificate material"
  openssl verify -CAfile "${root}" "${root}" >/dev/null || federation_die "${label} root is not self-verifying"
  openssl x509 -in "${root}" -noout -text | rg -q 'CA:TRUE' || federation_die "${label} certificate is not a CA"
}

render_bundle_values() {
  local root="$1"
  local trust_domain="$2"
  local output="$3"
  {
    printf '%s\n' 'meshConfig:' '  caCertificates:' '    - pem: |'
    sed 's/^/        /' "${root}"
    printf '%s\n' '      trustDomains:' "        - ${trust_domain}"
  } >"${output}"
  chmod 0600 "${output}"
}

assert_existing_binding_is_safe() {
  local cluster="$1"
  local expected_td="$2"
  local expected_root="$3"
  local context
  local mesh_config
  local count
  local td
  local pem
  local expected_fp
  local actual_fp

  context="$(federation_kind_context "${cluster}")"
  mesh_config="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  ! grep -Fq 'trustDomainAliases:' <<<"${mesh_config}" || federation_die "${cluster} contains prohibited trust-domain aliases"
  count="$(yq eval '.caCertificates // [] | length' - <<<"${mesh_config}")"
  [[ "${count}" == '0' || "${count}" == '1' ]] || federation_die "${cluster} has ${count} foreign-root bindings before P4 reconciliation"
  [[ "${count}" == '0' ]] && return
  td="$(yq eval -r '.caCertificates[0].trustDomains | join(" ")' - <<<"${mesh_config}")"
  [[ "${td}" == "${expected_td}" ]] || federation_die "${cluster} existing public root is bound to ${td}, not ${expected_td}"
  pem="$(yq eval -r '.caCertificates[0].pem' - <<<"${mesh_config}")"
  expected_fp="$(fingerprint "${expected_root}" | tr -d ':' | tr '[:lower:]' '[:upper:]')"
  actual_fp="$(printf '%s\n' "${pem}" | normalized_fingerprint_from_pem)"
  [[ "${actual_fp}" == "${expected_fp}" ]] || federation_die "${cluster} existing foreign public root fingerprint is unexpected"
}

assert_existing_authorization_is_safe() {
  local cluster="$1"
  local context
  local policies
  local count
  context="$(federation_kind_context "${cluster}")"
  policies="$(kubectl --context "${context}" get authorizationpolicy -A -o json)"
  count="$(jq '.items | length' <<<"${policies}")"
  if [[ "${cluster}" == b02-* ]]; then
    [[ "${count}" == '0' || "${count}" == '1' ]] || federation_die "${cluster} has ambiguous authorization state before P4"
    if [[ "${count}" == '1' ]]; then
      jq -e '
        .items[0].metadata.namespace == "pricing" and
        .items[0].metadata.name == "pricing-federation-default-deny" and
        .items[0].spec.action == "ALLOW" and
        .items[0].spec.selector.matchLabels == {"app":"pricing"} and
        ((.items[0].spec.rules // []) | length == 0)
      ' >/dev/null <<<"${policies}" || federation_die "${cluster} existing authorization policy is not the exact empty P4 default-deny"
    fi
  else
    [[ "${count}" == '0' ]] || federation_die "${cluster} contains authorization state outside B02 ownership"
  fi
}

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  federation_wait_for_target_conformance "${cluster}" 30 || \
    federation_die "${cluster} is not an exact conforming federation target; refusing P4 mutation"
  context="$(federation_kind_context "${cluster}")"
  peer="$(federation_cluster_peer "${cluster}")"
  remote_names="$(kubectl --context "${context}" -n istio-system get secrets -l 'istio/multiCluster=true' -o json | \
    jq -r '[.items[].metadata.name] | sort | join(" ")')"
  [[ "${remote_names}" == "istio-remote-secret-${peer}" ]] || federation_die "${cluster} discovery credential graph drifted before P4"
  assert_existing_authorization_is_safe "${cluster}"
done

for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  federation_docker_network_exists "$(federation_p3_edge_network "${owner}")" || federation_die "P3 edge network for ${owner} is absent"
  context="$(federation_kind_context "${owner}")"
  [[ "$(kubectl --context "${context}" -n istio-system get service "istio-federation-gateway-${owner}" -o jsonpath='{.status.loadBalancer.ingress[0].ip}')" == "$(federation_p3_gateway_ip "${owner}")" ]] || \
    federation_die "${owner} P3 edge gateway address drifted"
done

b01_root="${pki_dir}/b01/root-cert.pem"
b02_root="${pki_dir}/b02/root-cert.pem"
validate_public_root "${b01_root}" B01
validate_public_root "${b02_root}" B02
[[ "$(fingerprint "${b01_root}")" != "$(fingerprint "${b02_root}")" ]] || federation_die 'B01 and B02 root certificates are identical'
b01_key_hash="$(openssl x509 -in "${b01_root}" -pubkey -noout | openssl pkey -pubin -outform DER | openssl dgst -sha256 | awk '{print $NF}')"
b02_key_hash="$(openssl x509 -in "${b02_root}" -pubkey -noout | openssl pkey -pubin -outform DER | openssl dgst -sha256 | awk '{print $NF}')"
[[ "${b01_key_hash}" != "${b02_key_hash}" ]] || federation_die 'B01 and B02 public roots reuse one key'

for cluster in b01-a b01-b; do
  assert_existing_binding_is_safe "${cluster}" "${FEDERATION_B02_TRUST_DOMAIN}" "${b02_root}"
done
for cluster in b02-a b02-b; do
  assert_existing_binding_is_safe "${cluster}" "${FEDERATION_B01_TRUST_DOMAIN}" "${b01_root}"
done

mkdir -p "${render_dir}"
chmod 0700 "${state_dir}" "${state_dir}/rendered" "${render_dir}"
b01_values="${render_dir}/b01-trust-b02.yaml"
b02_values="${render_dir}/b02-trust-b01.yaml"
render_bundle_values "${b02_root}" "${FEDERATION_B02_TRUST_DOMAIN}" "${b01_values}"
render_bundle_values "${b01_root}" "${FEDERATION_B01_TRUST_DOMAIN}" "${b02_values}"

for cluster in b01-a b01-b; do
  kubectl --context "$(federation_kind_context "${cluster}")" apply \
    -f "${ROOT_DIR}/gitops/federation/federation/b01-to-b02/public-bundles/b01-trust-b02.yaml" >/dev/null
done
for cluster in b02-a b02-b; do
  context="$(federation_kind_context "${cluster}")"
  kubectl --context "${context}" apply \
    -f "${ROOT_DIR}/gitops/federation/federation/b01-to-b02/public-bundles/b02-trust-b01.yaml" >/dev/null
  # Deny before widening authentication so a partial apply never creates an
  # unguarded B01-to-B02 success window.
  kubectl --context "${context}" apply \
    -f "${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b02-authentication/pricing-default-deny.yaml" >/dev/null
done

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  domain="$(federation_cluster_domain "${cluster}")"
  context="$(federation_kind_context "${cluster}")"
  if [[ "${domain}" == 'b01' ]]; then
    bundle_values="${b01_values}"
  else
    bundle_values="${b02_values}"
  fi
  federation_log "Reconciling bound foreign public root into ${cluster}"
  helm upgrade istiod "${istio_home}/manifests/charts/istio-control/istio-discovery" \
    --kube-context "${context}" --namespace istio-system \
    --values "${ROOT_DIR}/gitops/federation/domains/${domain}/mesh-config/istiod-values.yaml" \
    --values "${ROOT_DIR}/gitops/federation/platform/${cluster}/istiod-values.yaml" \
    --values "${bundle_values}" --wait --timeout 5m >/dev/null
  kubectl --context "${context}" -n istio-system rollout status deployment/istiod --timeout=240s >/dev/null
done

federation_log "P4 public roots reconciled directly: B01=$(fingerprint "${b01_root}") B02=$(fingerprint "${b02_root}")"
federation_log 'P4 retains exact P3 routes and B02 empty default-deny; no exact principal grant exists'
