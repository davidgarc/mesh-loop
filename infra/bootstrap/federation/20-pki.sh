#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

federation_require_runtime_cmds
federation_require_cmd openssl
federation_ensure_docker_running

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  federation_target_cluster_owned "${cluster}" || \
    federation_die "${cluster} is not an exact federation-owned target; refusing PKI generation or install"
done

pki_dir="$(federation_state_dir)/pki"
ext_file="${pki_dir}/ca-extensions.cnf"

require_complete_or_empty() {
  local expected=(
    b01/root-key.pem b01/root-cert.pem
    b01/b01-a/ca-key.pem b01/b01-a/ca-cert.pem b01/b01-a/cert-chain.pem b01/b01-a/root-cert.pem
    b01/b01-b/ca-key.pem b01/b01-b/ca-cert.pem b01/b01-b/cert-chain.pem b01/b01-b/root-cert.pem
    b02/root-key.pem b02/root-cert.pem
    b02/b02-a/ca-key.pem b02/b02-a/ca-cert.pem b02/b02-a/cert-chain.pem b02/b02-a/root-cert.pem
    b02/b02-b/ca-key.pem b02/b02-b/ca-cert.pem b02/b02-b/cert-chain.pem b02/b02-b/root-cert.pem
  )
  local present=0
  local path

  [[ -d "${pki_dir}" ]] || return 0
  for path in "${expected[@]}"; do
    [[ ! -e "${pki_dir}/${path}" ]] || present=$((present + 1))
  done
  (( present == 0 || present == ${#expected[@]} )) || \
    federation_die "partial PKI state detected (${present}/${#expected[@]}); run federation-down and recreate it"
}

write_extensions() {
  umask 077
  mkdir -p "${pki_dir}"
  chmod 0700 "${pki_dir}"
  if [[ ! -s "${ext_file}" ]]; then
    printf '%s\n' \
      '[v3_intermediate_ca]' \
      'basicConstraints = critical,CA:true,pathlen:0' \
      'keyUsage = critical,keyCertSign,cRLSign' \
      'subjectKeyIdentifier = hash' \
      'authorityKeyIdentifier = keyid:always,issuer' >"${ext_file}"
  fi
  chmod 0600 "${ext_file}"
}

generate_domain_root() {
  local domain="$1"
  local trust_domain="$2"
  local domain_dir="${pki_dir}/${domain}"
  local domain_label

  [[ ! -s "${domain_dir}/root-key.pem" ]] || return
  domain_label="$(federation_domain_label "${domain}")"
  federation_log "Generating offline ${domain_label} demo root"
  mkdir -p "${domain_dir}"
  chmod 0700 "${domain_dir}"
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 \
    -out "${domain_dir}/root-key.pem" >/dev/null 2>&1
  openssl req -x509 -new -sha256 -days 3650 \
    -key "${domain_dir}/root-key.pem" \
    -subj "/CN=mesh-loop-${domain}-offline-root/O=Mesh Loop ${domain_label}" \
    -addext 'basicConstraints=critical,CA:true,pathlen:1' \
    -addext 'keyUsage=critical,keyCertSign,cRLSign' \
    -addext 'subjectKeyIdentifier=hash' \
    -out "${domain_dir}/root-cert.pem" >/dev/null 2>&1
  chmod 0600 "${domain_dir}/root-key.pem"
  chmod 0644 "${domain_dir}/root-cert.pem"
  federation_log "Generated ${domain_label} root for ${trust_domain}; private key remains only under ignored mode-0700 PKI state"
}

generate_cluster_intermediate() {
  local cluster="$1"
  local domain
  local domain_dir
  local issuer_dir
  local domain_label

  domain="$(federation_cluster_domain "${cluster}")"
  domain_dir="${pki_dir}/${domain}"
  issuer_dir="${domain_dir}/${cluster}"
  domain_label="$(federation_domain_label "${domain}")"
  [[ ! -s "${issuer_dir}/ca-key.pem" ]] || return

  federation_log "Generating per-cluster issuer ${cluster}-ca under ${domain_label} root"
  mkdir -p "${issuer_dir}"
  chmod 0700 "${issuer_dir}"
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 \
    -out "${issuer_dir}/ca-key.pem" >/dev/null 2>&1
  openssl req -new -sha256 -key "${issuer_dir}/ca-key.pem" \
    -subj "/CN=${cluster}-ca/O=Mesh Loop ${domain_label}" \
    -out "${issuer_dir}/issuer.csr" >/dev/null 2>&1
  openssl x509 -req -sha256 -days 1825 \
    -in "${issuer_dir}/issuer.csr" \
    -CA "${domain_dir}/root-cert.pem" \
    -CAkey "${domain_dir}/root-key.pem" \
    -CAcreateserial -extfile "${ext_file}" -extensions v3_intermediate_ca \
    -out "${issuer_dir}/ca-cert.pem" >/dev/null 2>&1
  awk '1' "${issuer_dir}/ca-cert.pem" "${domain_dir}/root-cert.pem" >"${issuer_dir}/cert-chain.pem"
  cp "${domain_dir}/root-cert.pem" "${issuer_dir}/root-cert.pem"
  rm -f "${issuer_dir}/issuer.csr"
  chmod 0600 "${issuer_dir}/ca-key.pem"
  chmod 0644 "${issuer_dir}/ca-cert.pem" "${issuer_dir}/cert-chain.pem" "${issuer_dir}/root-cert.pem"
}

validate_pki() {
  local cluster
  local domain
  local foreign
  local issuer_dir

  cmp -s "${pki_dir}/b01/root-cert.pem" "${pki_dir}/b02/root-cert.pem" && \
    federation_die 'B01 and B02 root certificates are unexpectedly identical'
  for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
    domain="$(federation_cluster_domain "${cluster}")"
    [[ "${domain}" == 'b01' ]] && foreign='b02' || foreign='b01'
    issuer_dir="${pki_dir}/${domain}/${cluster}"
    openssl verify -CAfile "${pki_dir}/${domain}/root-cert.pem" "${issuer_dir}/ca-cert.pem" >/dev/null || \
      federation_die "${cluster} issuer does not verify to its own $(federation_domain_label "${domain}") root"
    if openssl verify -CAfile "${pki_dir}/${foreign}/root-cert.pem" "${issuer_dir}/ca-cert.pem" >/dev/null 2>&1; then
      federation_die "${cluster} issuer unexpectedly verifies to foreign $(federation_domain_label "${foreign}") root"
    fi
  done
}

install_cluster_issuer() {
  local cluster="$1"
  local domain
  local issuer_dir
  local context

  domain="$(federation_cluster_domain "${cluster}")"
  issuer_dir="${pki_dir}/${domain}/${cluster}"
  context="$(federation_kind_context "${cluster}")"
  federation_log "Installing only ${cluster}-ca issuer material into ${context}/istio-system"
  kubectl --context "${context}" create namespace istio-system --dry-run=client -o yaml | \
    kubectl --context "${context}" apply -f - >/dev/null
  kubectl --context "${context}" -n istio-system create secret generic cacerts \
    --from-file="ca-cert.pem=${issuer_dir}/ca-cert.pem" \
    --from-file="ca-key.pem=${issuer_dir}/ca-key.pem" \
    --from-file="root-cert.pem=${issuer_dir}/root-cert.pem" \
    --from-file="cert-chain.pem=${issuer_dir}/cert-chain.pem" \
    --dry-run=client -o yaml | kubectl --context "${context}" apply -f - >/dev/null
}

require_complete_or_empty
write_extensions
generate_domain_root b01 "${FEDERATION_B01_TRUST_DOMAIN}"
generate_domain_root b02 "${FEDERATION_B02_TRUST_DOMAIN}"
for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  generate_cluster_intermediate "${cluster}"
done
validate_pki
for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  install_cluster_issuer "${cluster}"
done

federation_log 'P2 PKI ready: two offline roots, four cluster-local issuers, no key material in mgmt or Git'
