#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

fail() {
  printf 'FAIL P2 PKI: %s\n' "$*" >&2
  exit 1
}

for command_name in jq kubectl openssl; do
  federation_require_cmd "${command_name}"
done
umask 077
pki_dir="$(federation_state_dir)/pki"
istioctl="$(federation_istioctl)"
[[ -x "${istioctl}" ]] || fail 'pinned istioctl is absent'

directory_mode() {
  if stat -f '%Lp' "$1" >/dev/null 2>&1; then
    stat -f '%Lp' "$1"
  else
    stat -c '%a' "$1"
  fi
}

[[ "$(directory_mode "${pki_dir}")" == '700' ]] || fail "${pki_dir} is not mode 0700"
for protected_dir in "${pki_dir}/b01" "${pki_dir}/b01/b01-a" "${pki_dir}/b01/b01-b" \
  "${pki_dir}/b02" "${pki_dir}/b02/b02-a" "${pki_dir}/b02/b02-b"; do
  [[ "$(directory_mode "${protected_dir}")" == '700' ]] || fail "${protected_dir} is not mode 0700"
done
for private_key in "${pki_dir}/b01/root-key.pem" "${pki_dir}/b01/b01-a/ca-key.pem" "${pki_dir}/b01/b01-b/ca-key.pem" \
  "${pki_dir}/b02/root-key.pem" "${pki_dir}/b02/b02-a/ca-key.pem" "${pki_dir}/b02/b02-b/ca-key.pem"; do
  [[ "$(directory_mode "${private_key}")" == '600' ]] || fail "${private_key} is not mode 0600"
done
b01_fingerprint="$(openssl x509 -in "${pki_dir}/b01/root-cert.pem" -noout -fingerprint -sha256)"
b02_fingerprint="$(openssl x509 -in "${pki_dir}/b02/root-cert.pem" -noout -fingerprint -sha256)"
[[ "${b01_fingerprint}" != "${b02_fingerprint}" ]] || fail 'B01 and B02 root fingerprints match'
b01_public_key_hash="$(openssl x509 -in "${pki_dir}/b01/root-cert.pem" -pubkey -noout | openssl pkey -pubin -outform DER 2>/dev/null | openssl dgst -sha256)"
b02_public_key_hash="$(openssl x509 -in "${pki_dir}/b02/root-cert.pem" -pubkey -noout | openssl pkey -pubin -outform DER 2>/dev/null | openssl dgst -sha256)"
[[ "${b01_public_key_hash}" != "${b02_public_key_hash}" ]] || fail 'B01 and B02 root public keys match'
printf 'B01 root %s public-key-%s\nB02 root %s public-key-%s\n' \
  "${b01_fingerprint}" "${b01_public_key_hash}" "${b02_fingerprint}" "${b02_public_key_hash}"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/mesh-loop-p2-pki.XXXXXX")"
cleanup_tmp() {
  rm -f "${tmp_dir}"/*
  rmdir "${tmp_dir}"
}
trap cleanup_tmp EXIT

: >"${tmp_dir}/intermediate-fingerprints"
: >"${tmp_dir}/intermediate-public-key-hashes"

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  domain="$(federation_cluster_domain "${cluster}")"
  [[ "${domain}" == 'b01' ]] && foreign='b02' || foreign='b01'
  issuer_dir="${pki_dir}/${domain}/${cluster}"
  openssl verify -CAfile "${pki_dir}/${domain}/root-cert.pem" "${issuer_dir}/ca-cert.pem" >/dev/null || \
    fail "${cluster} intermediate does not verify to $(federation_domain_label "${domain}") root"
  if openssl verify -CAfile "${pki_dir}/${foreign}/root-cert.pem" "${issuer_dir}/ca-cert.pem" >/dev/null 2>&1; then
    fail "${cluster} intermediate verifies to foreign $(federation_domain_label "${foreign}") root"
  fi
  openssl x509 -in "${issuer_dir}/ca-cert.pem" -noout -fingerprint -sha256 >>"${tmp_dir}/intermediate-fingerprints"
  openssl x509 -in "${issuer_dir}/ca-cert.pem" -pubkey -noout | \
    openssl pkey -pubin -outform DER 2>/dev/null | openssl dgst -sha256 >>"${tmp_dir}/intermediate-public-key-hashes"

  context="$(federation_kind_context "${cluster}")"
  [[ "$(kubectl --context "${context}" -n istio-system get secret cacerts -o json | jq -r '.data | keys | sort | join(" ")')" == \
    'ca-cert.pem ca-key.pem cert-chain.pem root-cert.pem' ]] || fail "${cluster} cacerts keys are not exact"
  for item in ca-cert.pem ca-key.pem cert-chain.pem root-cert.pem; do
    kubectl --context "${context}" -n istio-system get secret cacerts \
      -o "jsonpath={.data.${item//./\\.}}" | openssl base64 -d -A >"${tmp_dir}/${cluster}-${item}"
    cmp -s "${tmp_dir}/${cluster}-${item}" "${issuer_dir}/${item}" || \
      fail "${cluster} cacerts ${item} is not its own issuer material"
  done
  openssl pkey -in "${tmp_dir}/${cluster}-ca-key.pem" -pubout >"${tmp_dir}/${cluster}-key.pub" 2>/dev/null
  openssl x509 -in "${tmp_dir}/${cluster}-ca-cert.pem" -pubkey -noout >"${tmp_dir}/${cluster}-cert.pub"
  cmp -s "${tmp_dir}/${cluster}-key.pub" "${tmp_dir}/${cluster}-cert.pub" || fail "${cluster} issuer key does not match its certificate"

  namespace="$(federation_cluster_app_namespace "${cluster}")"
  app="$(federation_cluster_app_name "${cluster}")"
  pod="$(kubectl --context "${context}" -n "${namespace}" get pod -l "app=${app}-client" -o jsonpath='{.items[0].metadata.name}')"
  leaf_chain="$("${istioctl}" --context "${context}" proxy-config secret "${pod}.${namespace}" -o json | \
    jq -r '.dynamicActiveSecrets[] | select(.name == "default") | .secret.tlsCertificate.certificateChain.inlineBytes' | \
    openssl base64 -d -A)"
  [[ "${leaf_chain}" != *'PRIVATE KEY'* ]] || fail "${cluster} public workload chain unexpectedly contains private material"
  printf '%s\n' "${leaf_chain}" >"${tmp_dir}/${cluster}-workload-chain.pem"
  awk '
    /-----BEGIN CERTIFICATE-----/ { cert += 1 }
    cert > 0 { print > (prefix "-" cert ".pem") }
  ' prefix="${tmp_dir}/${cluster}-workload" "${tmp_dir}/${cluster}-workload-chain.pem"
  openssl verify -CAfile "${pki_dir}/${domain}/root-cert.pem" -untrusted "${issuer_dir}/ca-cert.pem" \
    "${tmp_dir}/${cluster}-workload-1.pem" >/dev/null || fail "${cluster} workload chain does not verify to its local root"
  leaf_san="$(openssl x509 -in "${tmp_dir}/${cluster}-workload-1.pem" -noout -ext subjectAltName)"
  expected_uri="URI:spiffe://$(federation_cluster_trust_domain "${cluster}")/ns/${namespace}/sa/${app}"
  grep -Fq "${expected_uri}" <<<"${leaf_san}" || fail "${cluster} workload leaf lacks ${expected_uri}"
  printf '%s leaf URI SAN: %s\n' "${cluster}" "${expected_uri}"

  effective_roots="$("${istioctl}" --context "${context}" proxy-config secret "${pod}.${namespace}" -o json | \
    jq -r '.dynamicActiveSecrets[] | select(.name == "ROOTCA") | .secret.validationContext.trustedCa.inlineBytes' | \
    openssl base64 -d -A)"
  [[ "$(grep -c -- '-----BEGIN CERTIFICATE-----' <<<"${effective_roots}")" == '1' ]] || \
    fail "${cluster} SDS ROOTCA is not exactly one local root"
  printf '%s\n' "${effective_roots}" >"${tmp_dir}/${cluster}-effective-root.pem"
  effective_fingerprint="$(openssl x509 -in "${tmp_dir}/${cluster}-effective-root.pem" -noout -fingerprint -sha256)"
  local_fingerprint="$(openssl x509 -in "${pki_dir}/${domain}/root-cert.pem" -noout -fingerprint -sha256)"
  [[ "${effective_fingerprint}" == "${local_fingerprint}" ]] || fail "${cluster} SDS ROOTCA is not its local $(federation_domain_label "${domain}") root"
done

[[ "$(sort -u "${tmp_dir}/intermediate-fingerprints" | wc -l | tr -d ' ')" == '4' ]] || fail 'four intermediate certificate fingerprints are not unique'
[[ "$(sort -u "${tmp_dir}/intermediate-public-key-hashes" | wc -l | tr -d ' ')" == '4' ]] || fail 'four intermediate public keys are not unique'

mgmt_key_data="$(kubectl --context kind-mgmt get secrets -A -o json | jq '[.items[] | (.data // {}) | keys[] | select(test("(root-key|ca-key|private|kubeconfig)"; "i"))] | length')"
[[ "${mgmt_key_data}" == '0' ]] || fail 'mgmt contains private-key or kubeconfig-shaped Secret data'
[[ "$(kubectl --context kind-mgmt get secrets -A -l 'istio/multiCluster=true' -o json | jq '.items | length')" == '0' ]] || \
  fail 'mgmt contains an Istio remote secret'

if git grep -nE 'BEGIN ([A-Z]+ )?PRIVATE KEY|client-key-data:|client-certificate-data:|^[[:space:]]*token:' -- . \
  ':(exclude)docs/mesh-loop-implementation-spec.md' \
  ':(exclude)tests/federation/pki-boundaries.sh' \
  ':(exclude)tests/federation/static.sh'; then
  fail 'Git contains private-key, kubeconfig, or bearer-token material'
fi
if [[ -d .demo/federation/evidence ]] && rg -n 'BEGIN ([A-Z]+ )?PRIVATE KEY|client-key-data:|client-certificate-data:|^[[:space:]]*token:' .demo/federation/evidence; then
  fail 'evidence contains private-key, kubeconfig, or bearer-token material'
fi

printf 'PASS P2 PKI: distinct roots; four own-root-only intermediates; exact issuer custody and leaf URI SANs; mgmt/Git/evidence key-free\n'
