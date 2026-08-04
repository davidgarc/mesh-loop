#!/usr/bin/env bash
set -euo pipefail
umask 077

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"
# shellcheck source=p7-rotation-lib.sh
source "${ROOT_DIR}/infra/bootstrap/federation/p7-rotation-lib.sh"

P7_PRIVATE_MARKER='PRIVATE'" "'KEY'
P7_CLIENT_KEY_MARKER='client-key-'""'data:'
P7_CLIENT_CERT_MARKER='client-certificate-'""'data:'
P7_TOKEN_MARKER='to'""'ken:'
P7_PRIVATE_PEM_PATTERN="-----BEGIN ([A-Z]+ )?${P7_PRIVATE_MARKER}-----"

action="${1:-}"
operation_id="${2:-}"
case "${action}" in
  shorten-demo-ttl | restore-demo-ttl | recover-demo-ttl | prepare | overlap | rotate-b01-a | rotate-b01-b | retire-old | rollback | \
    emergency-revoke | emergency-recover) ;;
  *)
    federation_die \
      'usage: 60-rotation.sh shorten-demo-ttl|restore-demo-ttl|recover-demo-ttl|prepare|overlap|rotate-b01-a|rotate-b01-b|retire-old|rollback|emergency-revoke|emergency-recover ID'
    ;;
esac
p7_require_id "${operation_id}" || federation_die 'invalid P7 operation ID'

for command_name in base64 curl date docker git jq kubectl openssl rg sed yq; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running
for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  federation_wait_for_target_conformance "${cluster}" 30 ||
    federation_die "${cluster} is not an exact conforming federation target"
done

state_dir="$(federation_state_dir)"
pki_dir="${state_dir}/pki"
rotation_dir="${pki_dir}/rotations/b01/${operation_id}"
emergency_dir="${state_dir}/p7/emergency/${operation_id}"
ttl_dir="${state_dir}/p7/rehearsal-ttl/${operation_id}"
worktree="$(federation_gitops_worktree)"
istioctl="$(federation_istioctl)"
pf_log=''
pf_pid=''

cleanup() {
  [[ -z "${pf_pid}" ]] || kill "${pf_pid}" >/dev/null 2>&1 || true
  [[ -z "${pf_log}" ]] || rm -f -- "${pf_log}"
}
trap cleanup EXIT

[[ -x "${istioctl}" ]] || federation_die 'pinned istioctl is absent'
[[ -d "${worktree}/.git" ]] ||
  federation_die 'runtime Git is absent; run federation-management-gitops first'
federation_git -C "${worktree}" diff --quiet ||
  federation_die 'runtime Git worktree has unstaged drift'
federation_git -C "${worktree}" diff --cached --quiet ||
  federation_die 'runtime Git worktree has staged drift'

pf_log="$(mktemp "${TMPDIR:-/tmp}/mesh-loop-federation-p7-gitea.XXXXXX")"
pf_pid="$(federation_gitops_start_port_forward "${pf_log}")"
federation_gitops_wait_for_gitea || federation_die 'target runtime Git did not become reachable'
federation_git -C "${worktree}" pull --ff-only origin main >/dev/null

old_b01_root="${pki_dir}/b01/root-cert.pem"
b02_root="${pki_dir}/b02/root-cert.pem"
new_b01_root="${rotation_dir}/root-cert.pem"
metadata_file="${rotation_dir}/metadata.json"
stage_file="${rotation_dir}/stage"

rotation_stage() {
  if [[ -s "${stage_file}" ]]; then
    printf '%s\n' "$(<"${stage_file}")"
  else
    printf '%s\n' absent
  fi
}

write_rotation_stage() {
  p7_assert_rotation_path "${state_dir}" "${operation_id}" "${stage_file}" ||
    federation_die 'unsafe rotation stage path'
  printf '%s\n' "$1" >"${stage_file}"
  chmod 0600 "${stage_file}"
}

write_rotation_value() {
  local name="$1"
  local value="$2"
  local destination="${rotation_dir}/${name}"
  p7_assert_rotation_path "${state_dir}" "${operation_id}" "${destination}" ||
    federation_die 'unsafe rotation state path'
  printf '%s\n' "${value}" >"${destination}"
  chmod 0600 "${destination}"
}

read_rotation_value() {
  local source="${rotation_dir}/$1"
  [[ -s "${source}" ]] || federation_die "rotation state $1 is absent"
  printf '%s\n' "$(<"${source}")"
}

require_rotation_state() {
  local actual
  local expected
  actual="$(rotation_stage)"
  shift 0
  for expected in "$@"; do
    [[ "${actual}" != "${expected}" ]] || return 0
  done
  federation_die "rotation ${operation_id} is at ${actual}; expected: $*"
}

assert_base_pki() {
  local cluster
  local issuer
  [[ -f "${old_b01_root}" && ! -L "${old_b01_root}" ]] ||
    federation_die 'accepted B01 root is absent or a symlink'
  [[ -f "${b02_root}" && ! -L "${b02_root}" ]] ||
    federation_die 'accepted B02 root is absent or a symlink'
  [[ "$(p7_certificate_fingerprint "${old_b01_root}")" != \
      "$(p7_certificate_fingerprint "${b02_root}")" ]] ||
    federation_die 'B01 and B02 roots are unexpectedly identical'
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    issuer="${pki_dir}/b01/${cluster}"
    for file in ca-key.pem ca-cert.pem cert-chain.pem root-cert.pem; do
      [[ -f "${issuer}/${file}" && ! -L "${issuer}/${file}" ]] ||
        federation_die "accepted ${cluster} issuer ${file} is absent or a symlink"
    done
    openssl verify -CAfile "${old_b01_root}" "${issuer}/ca-cert.pem" >/dev/null ||
      federation_die "accepted ${cluster} issuer does not verify to the old B01 root"
  done
}

assert_b02_root_unchanged() {
  local expected
  [[ -s "${metadata_file}" ]] || federation_die 'rotation metadata is absent'
  expected="$(jq -r '.b02BaselineRoot.fingerprint' "${metadata_file}")"
  [[ "$(p7_certificate_fingerprint "${b02_root}")" == "${expected}" ]] ||
    federation_die 'B02 root changed during the B01-only rotation'
}

generate_intermediate() {
  local cluster="$1"
  local issuer_dir="${rotation_dir}/issuers/${cluster}"
  local extensions="${pki_dir}/ca-extensions.cnf"
  p7_assert_rotation_path "${state_dir}" "${operation_id}" "${issuer_dir}" ||
    federation_die 'unsafe issuer path'
  [[ -f "${extensions}" && ! -L "${extensions}" ]] ||
    federation_die 'accepted CA extensions file is absent or a symlink'
  mkdir -p "${issuer_dir}"
  chmod 0700 "${issuer_dir}"
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 \
    -out "${issuer_dir}/ca-key.pem" >/dev/null 2>&1
  openssl req -new -sha256 -key "${issuer_dir}/ca-key.pem" \
    -subj "/CN=${cluster}-ca-${operation_id}/O=Mesh Loop B01" \
    -out "${issuer_dir}/issuer.csr" >/dev/null 2>&1
  openssl x509 -req -sha256 -days 1825 \
    -in "${issuer_dir}/issuer.csr" \
    -CA "${new_b01_root}" -CAkey "${rotation_dir}/root-key.pem" \
    -CAcreateserial -extfile "${extensions}" -extensions v3_intermediate_ca \
    -out "${issuer_dir}/ca-cert.pem" >/dev/null 2>&1
  awk '1' "${issuer_dir}/ca-cert.pem" "${new_b01_root}" >"${issuer_dir}/cert-chain.pem"
  cp "${new_b01_root}" "${issuer_dir}/root-cert.pem"
  rm -f -- "${issuer_dir}/issuer.csr"
  chmod 0600 "${issuer_dir}/ca-key.pem"
  chmod 0644 "${issuer_dir}/ca-cert.pem" "${issuer_dir}/cert-chain.pem" \
    "${issuer_dir}/root-cert.pem"
}

extract_leaf_certificate() {
  local cluster="$1"
  local namespace="$2"
  local selector="$3"
  local destination="$4"
  local pod
  local chain
  pod="$(kubectl --context "kind-${cluster}" -n "${namespace}" get pod -l "${selector}" \
    -o jsonpath='{.items[0].metadata.name}')"
  chain="$("${istioctl}" --context "kind-${cluster}" proxy-config secret \
    "${pod}.${namespace}" -o json | jq -r \
    '.dynamicActiveSecrets[]? | select(.name == "default") | .secret.tlsCertificate.certificateChain.inlineBytes' | \
    base64 --decode)"
  [[ -n "${chain}" && "${chain}" != *'PRIVATE KEY'* ]] ||
    federation_die "${cluster}/${namespace}/${selector} public leaf chain is absent or unsafe"
  printf '%s\n' "${chain}" >"${destination}"
  chmod 0600 "${destination}"
  openssl x509 -in "${destination}" -noout >/dev/null ||
    federation_die "${cluster}/${namespace}/${selector} leaf certificate is invalid"
}

prepare_rotation() {
  local cluster
  local destination
  local leaf
  local max_epoch=0
  local epoch
  local intermediates
  local namespace
  local selector
  local slug
  local source_revision
  local runtime_revision
  assert_base_pki
  if [[ -e "${rotation_dir}" ]]; then
    [[ -s "${metadata_file}" && -s "${stage_file}" ]] ||
      federation_die 'partial B01 rotation state exists; preserve it for incident review and use a new ID'
    assert_b02_root_unchanged
    federation_log "P7 B01 rotation ${operation_id} is already prepared"
    return
  fi
  mkdir -p "${rotation_dir}/issuers" "${rotation_dir}/old-leaves"
  chmod 0700 "${pki_dir}/rotations" "${pki_dir}/rotations/b01" "${rotation_dir}" \
    "${rotation_dir}/issuers" "${rotation_dir}/old-leaves"
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 \
    -out "${rotation_dir}/root-key.pem" >/dev/null 2>&1
  openssl req -x509 -new -sha256 -days 3650 \
    -key "${rotation_dir}/root-key.pem" \
    -subj "/CN=mesh-loop-b01-offline-root-${operation_id}/O=Mesh Loop B01" \
    -addext 'basicConstraints=critical,CA:true,pathlen:1' \
    -addext 'keyUsage=critical,keyCertSign,cRLSign' \
    -addext 'subjectKeyIdentifier=hash' \
    -out "${new_b01_root}" >/dev/null 2>&1
  chmod 0600 "${rotation_dir}/root-key.pem"
  chmod 0644 "${new_b01_root}"
  [[ "$(p7_certificate_fingerprint "${new_b01_root}")" != \
      "$(p7_certificate_fingerprint "${old_b01_root}")" ]] ||
    federation_die 'new B01 root unexpectedly matches the old root'
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    generate_intermediate "${cluster}"
    openssl verify -CAfile "${new_b01_root}" \
      "${rotation_dir}/issuers/${cluster}/ca-cert.pem" >/dev/null ||
      federation_die "new ${cluster} issuer does not verify to the new B01 root"
    for leaf in checkout:app=checkout:checkout checkout:app=checkout-client:checkout-client \
      checkout:app=checkout-sibling-client:checkout-sibling-client \
      checkout-wrong:app=checkout-wrong-client:checkout-wrong-client \
      istio-system:istio=eastwestgateway:eastwestgateway; do
      IFS=: read -r namespace selector slug <<<"${leaf}"
      destination="${rotation_dir}/old-leaves/${cluster}-${slug}.pem"
      extract_leaf_certificate "${cluster}" "${namespace}" "${selector}" "${destination}"
      epoch="$(p7_certificate_not_after_epoch "${destination}")"
      ((epoch <= max_epoch)) || max_epoch="${epoch}"
    done
  done
  source_revision="$(git -C "${ROOT_DIR}" rev-parse HEAD)"
  runtime_revision="$(federation_gitops_current_revision)"
  intermediates="$(jq -n \
    --arg aFp "$(p7_certificate_fingerprint "${rotation_dir}/issuers/b01-a/ca-cert.pem")" \
    --arg aNotBefore "$(p7_certificate_not_before "${rotation_dir}/issuers/b01-a/ca-cert.pem")" \
    --arg aNotAfter "$(p7_certificate_not_after "${rotation_dir}/issuers/b01-a/ca-cert.pem")" \
    --arg bFp "$(p7_certificate_fingerprint "${rotation_dir}/issuers/b01-b/ca-cert.pem")" \
    --arg bNotBefore "$(p7_certificate_not_before "${rotation_dir}/issuers/b01-b/ca-cert.pem")" \
    --arg bNotAfter "$(p7_certificate_not_after "${rotation_dir}/issuers/b01-b/ca-cert.pem")" \
    '[{cluster:"b01-a",fingerprint:$aFp,notBefore:$aNotBefore,notAfter:$aNotAfter},{cluster:"b01-b",fingerprint:$bFp,notBefore:$bNotBefore,notAfter:$bNotAfter}]')"
  jq -n \
    --arg schemaVersion 'mesh-loop.federation.rotation/v1' \
    --arg rotationId "${operation_id}" --arg domain b01 --arg owner "${P7_OWNER}" \
    --arg sourceRevision "${source_revision}" --arg runtimeBaseRevision "${runtime_revision}" \
    --arg bundleVersion "p7-${operation_id}-overlap" \
    --arg createdAt "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" \
    --arg oldFp "$(p7_certificate_fingerprint "${old_b01_root}")" \
    --arg oldNotBefore "$(p7_certificate_not_before "${old_b01_root}")" \
    --arg oldNotAfter "$(p7_certificate_not_after "${old_b01_root}")" \
    --arg newFp "$(p7_certificate_fingerprint "${new_b01_root}")" \
    --arg newNotBefore "$(p7_certificate_not_before "${new_b01_root}")" \
    --arg newNotAfter "$(p7_certificate_not_after "${new_b01_root}")" \
    --arg b02Fp "$(p7_certificate_fingerprint "${b02_root}")" \
    --argjson oldLeafMaxNotAfterEpoch "${max_epoch}" \
    --argjson intermediates "${intermediates}" \
    '{schemaVersion:$schemaVersion,rotationId:$rotationId,domain:$domain,owner:$owner,sourceRevision:$sourceRevision,runtimeBaseRevision:$runtimeBaseRevision,bundleVersion:$bundleVersion,createdAt:$createdAt,oldRoot:{fingerprint:$oldFp,notBefore:$oldNotBefore,notAfter:$oldNotAfter},newRoot:{fingerprint:$newFp,notBefore:$newNotBefore,notAfter:$newNotAfter},b02BaselineRoot:{fingerprint:$b02Fp},oldLeafMaxNotAfterEpoch:$oldLeafMaxNotAfterEpoch,intermediates:$intermediates}' \
    >"${metadata_file}"
  chmod 0600 "${metadata_file}"
  ! rg -q -- \
    "${P7_PRIVATE_MARKER}|${P7_CLIENT_KEY_MARKER}|${P7_CLIENT_CERT_MARKER}|${P7_TOKEN_MARKER}" \
    "${metadata_file}" ||
    federation_die 'rotation metadata contains prohibited private material'
  write_rotation_stage prepared
  federation_log "P7 B01 rotation ${operation_id} prepared; private keys remain only under ignored mode-0700 rotation state"
}

assert_runtime_changes() {
  local scope="$1"
  local line
  local path
  while IFS= read -r line; do
    [[ -z "${line}" ]] && continue
    path="${line:3}"
    p7_runtime_path_allowed "${scope}" "${path}" ||
      federation_die "unexpected runtime Git change: ${path}"
  done < <(federation_git -C "${worktree}" status --porcelain --untracked-files=all)
  if rg -n -- \
    "${P7_PRIVATE_PEM_PATTERN}|${P7_CLIENT_KEY_MARKER}|${P7_CLIENT_CERT_MARKER}" \
    "${worktree}"; then
    federation_die 'runtime Git contains prohibited private material'
  fi
}

commit_runtime() {
  local scope="$1"
  local message="$2"
  local revision
  assert_runtime_changes "${scope}"
  revision="$(federation_gitops_commit_push "${message}")"
  federation_gitops_wait_revision "${revision}" ||
    federation_die "Argo CD did not reconcile all four Applications to ${revision}"
  printf '%s\n' "${revision}"
}

proxy_root_set() {
  local cluster="$1"
  local namespace="$2"
  local label="$3"
  local pod
  local audit_dir
  local file
  pod="$(kubectl --context "kind-${cluster}" -n "${namespace}" get pod -l "${label}" \
    -o jsonpath='{.items[0].metadata.name}')"
  audit_dir="$(mktemp -d "${TMPDIR:-/tmp}/mesh-loop-p7-roots.XXXXXX")"
  "${istioctl}" --context "kind-${cluster}" proxy-config secret "${pod}.${namespace}" -o json |
    jq -r '.dynamicActiveSecrets[]? | select(.name == "ROOTCA") | .secret.validationContext.trustedCa.inlineBytes' |
    base64 --decode >"${audit_dir}/bundle.pem"
  awk '/-----BEGIN CERTIFICATE-----/ {n += 1} n > 0 {print > (prefix n ".pem")}' \
    prefix="${audit_dir}/cert-" "${audit_dir}/bundle.pem"
  [[ -f "${audit_dir}/cert-1.pem" ]] || federation_die "${cluster}/${label} SDS roots are absent"
  for file in "${audit_dir}"/cert-*.pem; do
    p7_certificate_fingerprint "${file}"
  done | sort
  case "${audit_dir}" in
    "${TMPDIR:-/tmp}"/mesh-loop-p7-roots.*) rm -rf -- "${audit_dir}" ;;
    *) federation_die "unsafe temporary audit path: ${audit_dir}" ;;
  esac
}

assert_b02_effective_roots() {
  local expected
  local actual
  local cluster
  local pricing
  local listener
  expected="$(printf '%s\n' "$@" | sort -u)"
  for cluster in "${P7_B02_CLUSTERS[@]}"; do
    actual="$(proxy_root_set "${cluster}" pricing app=pricing)"
    [[ "${actual}" == "${expected}" ]] ||
      federation_die "${cluster} pricing SDS roots do not match the required P7 set"
    actual="$(proxy_root_set "${cluster}" istio-system istio=eastwestgateway)"
    [[ "${actual}" == "${expected}" ]] ||
      federation_die "${cluster} gateway SDS roots do not match the required P7 set"
    pricing="$(kubectl --context "kind-${cluster}" -n pricing get pod -l app=pricing \
      -o jsonpath='{.items[0].metadata.name}')"
    listener="$("${istioctl}" --context "kind-${cluster}" proxy-config listener \
      "${pricing}.pricing" --port 15006 -o json)"
    grep -Fq "${P7_B01_TRUST_DOMAIN}" <<<"${listener}" ||
      federation_die "${cluster} inbound listener lacks the exact B01 trust-domain matcher"
  done
}

run_matrix_hook() {
  local stage="$1"
  local revision="$2"
  local hook="${FEDERATION_P7_MATRIX_HOOK:-}"
  local before
  local after
  case "${hook}" in
    "${ROOT_DIR}"/tests/federation/p7-rotation-matrix.sh) ;;
    *) federation_die 'FEDERATION_P7_MATRIX_HOOK must be the exact tracked tests/federation/p7-rotation-matrix.sh path' ;;
  esac
  [[ -f "${hook}" && -x "${hook}" && ! -L "${hook}" ]] ||
    federation_die 'P7 matrix hook is absent, non-executable, or a symlink'
  git -C "${ROOT_DIR}" ls-files --error-unmatch "${hook#"${ROOT_DIR}/"}" >/dev/null 2>&1 ||
    federation_die 'P7 matrix hook must be tracked by the source repository'
  before="$(federation_gitops_current_revision)"
  P7_ROTATION_ID="${operation_id}" \
    P7_RUNTIME_REVISION="${revision}" \
    P7_OLD_B01_ROOT_CERT="${old_b01_root}" \
    P7_NEW_B01_ROOT_CERT="${new_b01_root}" \
    "${hook}" "${stage}"
  after="$(federation_gitops_current_revision)"
  [[ "${before}" == "${after}" ]] ||
    federation_die "matrix hook mutated runtime Git from ${before} to ${after}"
}

assert_key_custody() {
  local mgmt_private
  mgmt_private="$(kubectl --context kind-mgmt get secrets -A -o json | jq \
    '[.items[] | (.data // {}) | to_entries[] | select((.key | test("root-key|ca-key|private";"i")) or ((try (.value | @base64d) catch "") | test("PRIVATE KEY"))) ] | length')"
  [[ "${mgmt_private}" == '0' ]] || federation_die 'mgmt contains private-key-shaped Secret data'
  if [[ -d "${state_dir}/evidence" ]] && rg -n -- \
    "${P7_PRIVATE_PEM_PATTERN}|${P7_CLIENT_KEY_MARKER}|${P7_CLIENT_CERT_MARKER}|^[[:space:]]*${P7_TOKEN_MARKER}" \
    "${state_dir}/evidence"; then
    federation_die 'evidence contains prohibited private material'
  fi
}

apply_overlap() {
  local cluster
  local path
  local source_revision
  local bundle_version
  local revision
  require_rotation_state prepared overlap
  assert_b02_root_unchanged
  source_revision="$(jq -r '.sourceRevision' "${metadata_file}")"
  bundle_version="$(jq -r '.bundleVersion' "${metadata_file}")"
  for cluster in "${P7_B02_CLUSTERS[@]}"; do
    path="clusters/${cluster}/10-p4-mesh-config.yaml"
    p7_add_root_overlap "${worktree}/${path}" "${old_b01_root}" "${new_b01_root}" \
      "${bundle_version}" "${source_revision}" || federation_die "${cluster} overlap render failed"
  done
  revision="$(commit_runtime rotation "p7 ${operation_id}: add B01 old/new public-root overlap")"
  write_rotation_value overlap-revision "${revision}"
  assert_b02_effective_roots \
    "$(p7_certificate_fingerprint "${b02_root}")" \
    "$(p7_certificate_fingerprint "${old_b01_root}")" \
    "$(p7_certificate_fingerprint "${new_b01_root}")"
  run_matrix_hook overlap-old-leaves "${revision}"
  write_rotation_stage overlap
}

install_cluster_issuer() {
  local cluster="$1"
  local issuer_dir="$2"
  local context="kind-${cluster}"
  for file in ca-key.pem ca-cert.pem cert-chain.pem root-cert.pem; do
    [[ -f "${issuer_dir}/${file}" && ! -L "${issuer_dir}/${file}" ]] ||
      federation_die "${cluster} issuer ${file} is absent or a symlink"
  done
  openssl verify -CAfile "${issuer_dir}/root-cert.pem" "${issuer_dir}/ca-cert.pem" >/dev/null ||
    federation_die "${cluster} issuer does not verify to its root"
  kubectl --context "${context}" -n istio-system create secret generic cacerts \
    --from-file="ca-cert.pem=${issuer_dir}/ca-cert.pem" \
    --from-file="ca-key.pem=${issuer_dir}/ca-key.pem" \
    --from-file="root-cert.pem=${issuer_dir}/root-cert.pem" \
    --from-file="cert-chain.pem=${issuer_dir}/cert-chain.pem" \
    --dry-run=client -o yaml | kubectl --context "${context}" apply -f - >/dev/null
  kubectl --context "${context}" -n istio-system rollout restart deployment/istiod >/dev/null
  kubectl --context "${context}" -n istio-system rollout status deployment/istiod \
    --timeout=240s >/dev/null
}

restart_b01_workloads() {
  local cluster="$1"
  local context="kind-${cluster}"
  local deployment
  local namespace
  local nsdep
  for deployment in checkout checkout-client checkout-sibling-client; do
    kubectl --context "${context}" -n checkout rollout restart "deployment/${deployment}" >/dev/null
  done
  kubectl --context "${context}" -n checkout-wrong rollout restart \
    deployment/checkout-wrong-client >/dev/null
  kubectl --context "${context}" -n istio-system rollout restart \
    deployment/istio-eastwestgateway >/dev/null
  for deployment in checkout checkout-client checkout-sibling-client; do
    kubectl --context "${context}" -n checkout rollout status "deployment/${deployment}" \
      --timeout=240s >/dev/null
  done
  kubectl --context "${context}" -n checkout-wrong rollout status \
    deployment/checkout-wrong-client --timeout=240s >/dev/null
  kubectl --context "${context}" -n istio-system rollout status \
    deployment/istio-eastwestgateway --timeout=240s >/dev/null
  for nsdep in $(b01_proxy_deployments); do
    namespace="${nsdep%/*}"
    deployment="${nsdep#*/}"
    wait_single_ready_proxy_pod "${cluster}" "${namespace}" \
      "$(b01_proxy_selector "${namespace}" "${deployment}")"
  done
}

assert_ttl_path() {
  case "$1" in
    "${state_dir}/p7/rehearsal-ttl/${operation_id}" | \
      "${state_dir}/p7/rehearsal-ttl/${operation_id}"/*) return 0 ;;
    *) federation_die "unsafe rehearsal-TTL state path: $1" ;;
  esac
}

cluster_leaf_max_not_after_epoch() {
  local cluster="$1"
  local audit
  local leaf
  local namespace
  local selector
  local slug
  local epoch
  local max_epoch=0
  audit="$(mktemp "${TMPDIR:-/tmp}/mesh-loop-p7-ttl-leaf.XXXXXX")"
  for leaf in checkout:app=checkout:checkout checkout:app=checkout-client:checkout-client \
    checkout:app=checkout-sibling-client:checkout-sibling-client \
    checkout-wrong:app=checkout-wrong-client:checkout-wrong-client \
    istio-system:istio=eastwestgateway:eastwestgateway; do
    IFS=: read -r namespace selector slug <<<"${leaf}"
    extract_leaf_certificate "${cluster}" "${namespace}" "${selector}" "${audit}"
    epoch="$(p7_certificate_not_after_epoch "${audit}")"
    ((epoch <= max_epoch)) || max_epoch="${epoch}"
  done
  rm -f -- "${audit}"
  printf '%s\n' "${max_epoch}"
}

b01_proxy_deployments() {
  printf '%s\n' \
    checkout/checkout \
    checkout/checkout-client \
    checkout/checkout-sibling-client \
    checkout-wrong/checkout-wrong-client \
    istio-system/istio-eastwestgateway
}

b01_proxy_selector() {
  case "$1/$2" in
    checkout/checkout) printf '%s\n' app=checkout ;;
    checkout/checkout-client) printf '%s\n' app=checkout-client ;;
    checkout/checkout-sibling-client) printf '%s\n' app=checkout-sibling-client ;;
    checkout-wrong/checkout-wrong-client) printf '%s\n' app=checkout-wrong-client ;;
    istio-system/istio-eastwestgateway) printf '%s\n' istio=eastwestgateway ;;
    *) federation_die "unknown B01 proxy deployment $1/$2" ;;
  esac
}

wait_single_ready_proxy_pod() {
  local cluster="$1"
  local namespace="$2"
  local selector="$3"
  local pods
  for _ in {1..120}; do
    pods="$(kubectl --context "kind-${cluster}" -n "${namespace}" get pods -l "${selector}" -o json)"
    if [[ "$(jq '.items | length' <<<"${pods}")" == 1 ]] && \
      jq -e '.items[0].metadata.deletionTimestamp == null and any(.items[0].status.conditions[]?; .type == "Ready" and .status == "True")' \
        >/dev/null <<<"${pods}"; then
      return
    fi
    sleep 2
  done
  federation_die "${cluster}/${namespace}/${selector} did not converge to exactly one Ready proxy pod"
}

patch_proxy_secret_ttl() {
  local cluster="$1"
  local namespace="$2"
  local deployment="$3"
  local ttl="$4"
  local current
  local rendered
  local patch
  current="$(kubectl --context "kind-${cluster}" -n "${namespace}" get deployment "${deployment}" \
    -o json | jq -r '.spec.template.metadata.annotations["proxy.istio.io/config"] // "{}"')"
  jq -e 'type == "object"' >/dev/null <<<"${current}" || \
    federation_die "${cluster}/${namespace}/${deployment} proxy config annotation is not JSON"
  rendered="$(jq -c --arg ttl "${ttl}" \
    '.proxyMetadata = ((.proxyMetadata // {}) + {"SECRET_TTL":$ttl})' <<<"${current}")"
  patch="$(jq -nc --arg value "${rendered}" \
    '{spec:{template:{metadata:{annotations:{"proxy.istio.io/config":$value}}}}}')"
  kubectl --context "kind-${cluster}" -n "${namespace}" patch deployment "${deployment}" \
    --type=merge -p "${patch}" >/dev/null
}

restore_proxy_annotation() {
  local cluster="$1"
  local namespace="$2"
  local deployment="$3"
  local original_json="$4"
  local patch
  patch="$(jq -nc --argjson value "${original_json}" \
    '{spec:{template:{metadata:{annotations:{"proxy.istio.io/config":$value}}}}}')"
  kubectl --context "kind-${cluster}" -n "${namespace}" patch deployment "${deployment}" \
    --type=merge -p "${patch}" >/dev/null
}

assert_cluster_proxy_ttl() {
  local cluster="$1"
  local expected="$2"
  local nsdep
  local namespace
  local deployment
  local selector
  local value
  local xds
  for nsdep in $(b01_proxy_deployments); do
    namespace="${nsdep%/*}"
    deployment="${nsdep#*/}"
    selector="$(b01_proxy_selector "${namespace}" "${deployment}")"
    value="$(kubectl --context "kind-${cluster}" -n "${namespace}" get pod \
      -l "${selector}" \
      -o json | jq -r '[.items[0] | (((.spec.initContainers // []) + (.spec.containers // []))[]) | select(.name == "istio-proxy") | .env[]? | select(.name == "SECRET_TTL") | .value] | first // ""')"
    xds="$(kubectl --context "kind-${cluster}" -n "${namespace}" get pod \
      -l "${selector}" \
      -o json | jq -r '[.items[0] | (((.spec.initContainers // []) + (.spec.containers // []))[]) | select(.name == "istio-proxy") | .env[]? | select(.name == "PROXY_CONFIG_XDS_AGENT") | .value] | first // ""')"
    [[ "${value}" == "${expected}" ]] || \
      federation_die "${cluster}/${namespace}/${deployment} proxy SECRET_TTL is ${value:-absent}, expected ${expected:-absent}"
    [[ "${xds}" == true ]] || \
      federation_die "${cluster}/${namespace}/${deployment} lost PROXY_CONFIG_XDS_AGENT=true"
  done
}

render_runtime_proxy_ttl() {
  local cluster="$1"
  local ttl="$2"
  local path="clusters/${cluster}/40-p5-negative-callers.yaml"
  local file="${worktree}/${path}"
  p7_runtime_path_allowed ttl "${path}" || federation_die 'unsafe rehearsal-TTL runtime path'
  [[ -f "${file}" && ! -L "${file}" ]] || \
    federation_die "${cluster} negative-caller runtime manifest is absent or a symlink"
  P7_SECRET_TTL="${ttl}" yq eval -i \
    '(select(.kind == "Deployment") | .spec.template.metadata.annotations."proxy.istio.io/config") |=
      (from_json | .proxyMetadata = ((.proxyMetadata // {}) + {"SECRET_TTL":strenv(P7_SECRET_TTL)}) | to_json)' \
    "${file}"
  [[ "$(yq eval -N -r 'select(.kind == "Deployment") | .spec.template.metadata.annotations."proxy.istio.io/config" | from_json | .proxyMetadata.SECRET_TTL' "${file}" | sort -u)" == "${ttl}" ]] || \
    federation_die "${cluster} runtime proxy TTL render is not exact"
}

shorten_demo_ttl() {
  local ttl="${FEDERATION_P7_REHEARSAL_TTL:-10m}"
  local ttl_minutes
  local ttl_seconds
  local now
  local max_epoch
  local cluster
  local current
  local current_max
  local nsdep
  local namespace
  local deployment
  local annotation
  local runtime_base_revision
  local runtime_revision
  local status_file="${ttl_dir}/status"
  local annotations_file="${ttl_dir}/proxy-annotations.jsonl"
  [[ "${ttl}" =~ ^([5-9]|1[0-5])m$ ]] || \
    federation_die 'FEDERATION_P7_REHEARSAL_TTL must be 5m through 15m'
  ttl_minutes="${ttl%m}"
  ttl_seconds="$((ttl_minutes * 60))"
  if [[ -s "${status_file}" ]]; then
    [[ "$(<"${status_file}")" == shortened ]] || \
      federation_die 'rehearsal TTL was already restored; use a new operation ID'
    federation_log "P7 rehearsal TTL ${operation_id} is already shortened"
    return
  fi
  [[ ! -e "${ttl_dir}" ]] || federation_die 'partial rehearsal-TTL state exists; preserve it and use a new ID'
  mkdir -p "${ttl_dir}"
  chmod 0700 "${state_dir}/p7" "${state_dir}/p7/rehearsal-ttl" "${ttl_dir}"
  assert_ttl_path "${status_file}"
  : >"${annotations_file}"
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    for nsdep in $(b01_proxy_deployments); do
      namespace="${nsdep%/*}"
      deployment="${nsdep#*/}"
      annotation="$(kubectl --context "kind-${cluster}" -n "${namespace}" get deployment "${deployment}" \
        -o json | jq -c '.spec.template.metadata.annotations["proxy.istio.io/config"] // null')"
      jq -nc --arg cluster "${cluster}" --arg namespace "${namespace}" \
        --arg deployment "${deployment}" --argjson annotation "${annotation}" \
        '{cluster:$cluster,namespace:$namespace,deployment:$deployment,annotation:$annotation}' \
        >>"${annotations_file}"
    done
  done
  [[ "$(wc -l <"${annotations_file}" | tr -d ' ')" == 10 ]] || \
    federation_die 'did not capture the exact ten B01 proxy annotation baselines'
  runtime_base_revision="$(federation_gitops_current_revision)"
  printf '%s\n' "${runtime_base_revision}" >"${ttl_dir}/runtime-base-revision"
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    current="$(kubectl --context "kind-${cluster}" -n istio-system get deployment istiod -o json | \
      jq -r '[.spec.template.spec.containers[] | select(.name == "discovery") | .env[]? | select(.name == "DEFAULT_WORKLOAD_CERT_TTL") | .value] | first // ""')"
    current_max="$(kubectl --context "kind-${cluster}" -n istio-system get deployment istiod -o json | \
      jq -r '[.spec.template.spec.containers[] | select(.name == "discovery") | .env[]? | select(.name == "MAX_WORKLOAD_CERT_TTL") | .value] | first // ""')"
    [[ -z "${current}" && -z "${current_max}" ]] || \
      federation_die "${cluster} already has an unmanaged workload-certificate TTL ${current:-default-absent}/${current_max:-max-absent}"
    kubectl --context "kind-${cluster}" -n istio-system set env deployment/istiod \
      "DEFAULT_WORKLOAD_CERT_TTL=${ttl}" "MAX_WORKLOAD_CERT_TTL=${ttl}" >/dev/null
    kubectl --context "kind-${cluster}" -n istio-system rollout status deployment/istiod \
      --timeout=240s >/dev/null
    render_runtime_proxy_ttl "${cluster}" "${ttl}"
    runtime_revision="$(commit_runtime ttl "p7 ${operation_id}: set ${cluster} bounded proxy certificate TTL")"
    printf '%s %s\n' "${cluster}" "${runtime_revision}" >>"${ttl_dir}/runtime-revisions"
    for nsdep in $(b01_proxy_deployments); do
      namespace="${nsdep%/*}"
      deployment="${nsdep#*/}"
      patch_proxy_secret_ttl "${cluster}" "${namespace}" "${deployment}" "${ttl}"
    done
    restart_b01_workloads "${cluster}"
    assert_cluster_proxy_ttl "${cluster}" "${ttl}"
    now="$(date +%s)"
    max_epoch="$(cluster_leaf_max_not_after_epoch "${cluster}")"
    ((max_epoch > now + 120 && max_epoch <= now + ttl_seconds + 180)) || \
      federation_die "${cluster} active leaves do not reflect bounded rehearsal TTL ${ttl}"
    printf '%s %s\n' "${cluster}" "${max_epoch}" >>"${ttl_dir}/short-leaf-maxima"
  done
  printf '%s\n' "${ttl}" >"${ttl_dir}/ttl"
  printf '%s\n' shortened >"${status_file}"
  chmod 0600 "${annotations_file}" "${ttl_dir}/runtime-base-revision" \
    "${ttl_dir}/runtime-revisions" "${ttl_dir}/short-leaf-maxima" "${ttl_dir}/ttl" "${status_file}"
  federation_log "P7 Kind-only rehearsal TTL ${ttl} is effective on all active B01 workload and gateway leaves"
}

restore_demo_ttl() {
  local status_file="${ttl_dir}/status"
  local cluster
  local current
  local current_max
  local now
  local max_epoch
  local stage
  local expected_root
  local expected_issuer
  local nsdep
  local namespace
  local deployment
  local original
  local annotations_file="${ttl_dir}/proxy-annotations.jsonl"
  local runtime_base_revision
  local runtime_revision
  local path
  [[ -s "${status_file}" && -s "${ttl_dir}/ttl" && -s "${annotations_file}" && \
    -s "${ttl_dir}/runtime-base-revision" ]] || \
    federation_die 'rehearsal-TTL state is absent; shorten it first'
  if [[ "$(<"${status_file}")" == restored ]]; then
    federation_log "P7 rehearsal TTL ${operation_id} is already restored"
    return
  fi
  [[ "$(<"${status_file}")" == shortened ]] || federation_die 'rehearsal-TTL state is invalid'
  stage="$(rotation_stage)"
  case "${stage}" in
    retired)
      expected_root="${new_b01_root}"
      ;;
    rolled-back)
      expected_root="${old_b01_root}"
      ;;
    *) federation_die "restore-demo-ttl requires retired or rolled-back rotation, found ${stage}" ;;
  esac
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    current="$(kubectl --context "kind-${cluster}" -n istio-system get deployment istiod -o json | \
      jq -r '[.spec.template.spec.containers[] | select(.name == "discovery") | .env[]? | select(.name == "DEFAULT_WORKLOAD_CERT_TTL") | .value] | first // ""')"
    current_max="$(kubectl --context "kind-${cluster}" -n istio-system get deployment istiod -o json | \
      jq -r '[.spec.template.spec.containers[] | select(.name == "discovery") | .env[]? | select(.name == "MAX_WORKLOAD_CERT_TTL") | .value] | first // ""')"
    [[ "${current}" == "$(<"${ttl_dir}/ttl")" && "${current_max}" == "$(<"${ttl_dir}/ttl")" ]] || \
      federation_die "${cluster} rehearsal TTL drifted to ${current:-absent}/${current_max:-absent}"
    kubectl --context "kind-${cluster}" -n istio-system set env deployment/istiod \
      DEFAULT_WORKLOAD_CERT_TTL- MAX_WORKLOAD_CERT_TTL- >/dev/null
    kubectl --context "kind-${cluster}" -n istio-system rollout status deployment/istiod \
      --timeout=240s >/dev/null
  done
  runtime_base_revision="$(<"${ttl_dir}/runtime-base-revision")"
  [[ "${runtime_base_revision}" =~ ^[0-9a-f]{40}$ ]] || \
    federation_die 'rehearsal-TTL runtime base revision is invalid'
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    path="clusters/${cluster}/40-p5-negative-callers.yaml"
    p7_runtime_path_allowed ttl "${path}" || federation_die 'unsafe rehearsal-TTL restore path'
    federation_git -C "${worktree}" show "${runtime_base_revision}:${path}" >"${worktree}/${path}"
  done
  runtime_revision="$(commit_runtime ttl "p7 ${operation_id}: restore normal proxy certificate TTL")"
  printf '%s\n' "${runtime_revision}" >"${ttl_dir}/runtime-restore-revision"
  chmod 0600 "${ttl_dir}/runtime-restore-revision"
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    for nsdep in $(b01_proxy_deployments); do
      namespace="${nsdep%/*}"
      deployment="${nsdep#*/}"
      original="$(jq -c --arg cluster "${cluster}" --arg namespace "${namespace}" \
        --arg deployment "${deployment}" \
        'select(.cluster == $cluster and .namespace == $namespace and .deployment == $deployment) | .annotation' \
        "${annotations_file}")"
      [[ -n "${original}" ]] || \
        federation_die "missing proxy annotation baseline for ${cluster}/${namespace}/${deployment}"
      restore_proxy_annotation "${cluster}" "${namespace}" "${deployment}" "${original}"
    done
    restart_b01_workloads "${cluster}"
    assert_cluster_proxy_ttl "${cluster}" ''
    if [[ "${stage}" == retired ]]; then
      expected_issuer="${rotation_dir}/issuers/${cluster}/ca-cert.pem"
    else
      expected_issuer="${pki_dir}/b01/${cluster}/ca-cert.pem"
    fi
    assert_cluster_leaf_root "${cluster}" "${expected_root}" "${expected_issuer}"
    now="$(date +%s)"
    max_epoch="$(cluster_leaf_max_not_after_epoch "${cluster}")"
    ((max_epoch >= now + 20 * 60 * 60)) || \
      federation_die "${cluster} did not return to the normal long-lived issuance policy"
  done
  printf '%s\n' restored >"${status_file}"
  chmod 0600 "${status_file}"
  federation_log 'P7 rehearsal TTL removed; all B01 workload and gateway leaves are long-lived and rooted in the final accepted CA'
}

recover_demo_ttl() {
  local status_file="${ttl_dir}/status"
  local annotations_file="${ttl_dir}/proxy-annotations.jsonl"
  local cluster
  local current
  local nsdep
  local namespace
  local deployment
  local original
  local path
  local runtime_base_revision
  local runtime_revision
  [[ -s "${annotations_file}" && -s "${ttl_dir}/runtime-base-revision" ]] || \
    federation_die 'partial rehearsal-TTL recovery metadata is absent'
  runtime_base_revision="$(<"${ttl_dir}/runtime-base-revision")"
  [[ "${runtime_base_revision}" =~ ^[0-9a-f]{40}$ ]] || \
    federation_die 'partial rehearsal-TTL runtime base revision is invalid'
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    kubectl --context "kind-${cluster}" -n istio-system set env deployment/istiod \
      DEFAULT_WORKLOAD_CERT_TTL- MAX_WORKLOAD_CERT_TTL- >/dev/null
    kubectl --context "kind-${cluster}" -n istio-system rollout status deployment/istiod \
      --timeout=240s >/dev/null
    path="clusters/${cluster}/40-p5-negative-callers.yaml"
    p7_runtime_path_allowed ttl "${path}" || federation_die 'unsafe partial rehearsal-TTL recovery path'
    federation_git -C "${worktree}" show "${runtime_base_revision}:${path}" >"${worktree}/${path}"
  done
  if federation_git -C "${worktree}" diff --quiet; then
    runtime_revision="$(federation_gitops_current_revision)"
  else
    runtime_revision="$(commit_runtime ttl "p7 ${operation_id}: recover interrupted proxy certificate TTL")"
  fi
  printf '%s\n' "${runtime_revision}" >"${ttl_dir}/runtime-recovery-revision"
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    for nsdep in $(b01_proxy_deployments); do
      namespace="${nsdep%/*}"
      deployment="${nsdep#*/}"
      original="$(jq -c --arg cluster "${cluster}" --arg namespace "${namespace}" \
        --arg deployment "${deployment}" \
        'select(.cluster == $cluster and .namespace == $namespace and .deployment == $deployment) | .annotation' \
        "${annotations_file}")"
      [[ -n "${original}" ]] || \
        federation_die "missing recovery annotation for ${cluster}/${namespace}/${deployment}"
      restore_proxy_annotation "${cluster}" "${namespace}" "${deployment}" "${original}"
    done
    restart_b01_workloads "${cluster}"
    assert_cluster_proxy_ttl "${cluster}" ''
    assert_cluster_leaf_root "${cluster}" "${old_b01_root}" \
      "${pki_dir}/b01/${cluster}/ca-cert.pem"
    current="$(cluster_leaf_max_not_after_epoch "${cluster}")"
    ((current >= $(date +%s) + 20 * 60 * 60)) || \
      federation_die "${cluster} recovery did not restore normal leaf lifetime"
  done
  printf '%s\n' recovered >"${status_file}"
  chmod 0600 "${ttl_dir}/runtime-recovery-revision" "${status_file}"
  federation_log "P7 interrupted rehearsal TTL ${operation_id} recovered to the exact old-root, normal-lifetime state"
}

assert_cluster_leaf_root() {
  local cluster="$1"
  local root="$2"
  local issuer="$3"
  local leaf
  local namespace
  local label
  local selector
  local audit
  audit="$(mktemp "${TMPDIR:-/tmp}/mesh-loop-p7-leaf.XXXXXX")"
  for leaf in checkout:app=checkout:checkout checkout:app=checkout-client:checkout-client \
    checkout:app=checkout-sibling-client:checkout-sibling-client \
    checkout-wrong:app=checkout-wrong-client:checkout-wrong-client \
    istio-system:istio=eastwestgateway:eastwestgateway; do
    IFS=: read -r namespace selector label <<<"${leaf}"
    extract_leaf_certificate "${cluster}" "${namespace}" "${selector}" "${audit}"
    openssl verify -CAfile "${root}" -untrusted "${issuer}" "${audit}" >/dev/null ||
      federation_die "${cluster}/${label} active leaf does not verify to the expected root"
  done
  case "${audit}" in
    "${TMPDIR:-/tmp}"/mesh-loop-p7-leaf.*) rm -f -- "${audit}" ;;
    *) federation_die "unsafe temporary leaf path: ${audit}" ;;
  esac
}

rotate_cluster() {
  local cluster="$1"
  local expected_stage="$2"
  local completed_stage="$3"
  local hook_stage="$4"
  local revision
  require_rotation_state "${expected_stage}" "${completed_stage}"
  assert_b02_root_unchanged
  revision="$(read_rotation_value overlap-revision)"
  assert_b02_effective_roots \
    "$(p7_certificate_fingerprint "${b02_root}")" \
    "$(p7_certificate_fingerprint "${old_b01_root}")" \
    "$(p7_certificate_fingerprint "${new_b01_root}")"
  install_cluster_issuer "${cluster}" "${rotation_dir}/issuers/${cluster}"
  restart_b01_workloads "${cluster}"
  assert_cluster_leaf_root "${cluster}" "${new_b01_root}" \
    "${rotation_dir}/issuers/${cluster}/ca-cert.pem"
  if [[ "${cluster}" == 'b01-a' ]]; then
    assert_cluster_leaf_root b01-b "${old_b01_root}" "${pki_dir}/b01/b01-b/ca-cert.pem"
  else
    assert_cluster_leaf_root b01-a "${new_b01_root}" \
      "${rotation_dir}/issuers/b01-a/ca-cert.pem"
  fi
  run_matrix_hook "${hook_stage}" "${revision}"
  assert_key_custody
  write_rotation_stage "${completed_stage}"
}

retire_old_root() {
  local propagation="${FEDERATION_P7_PROPAGATION_SECONDS:-300}"
  local deadline
  local now
  local cluster
  local path
  local revision
  require_rotation_state b01-b-rotated retired
  [[ "${propagation}" =~ ^[0-9]+$ && "${propagation}" -ge 60 ]] ||
    federation_die 'FEDERATION_P7_PROPAGATION_SECONDS must be an integer of at least 60'
  deadline="$(( $(jq -r '.oldLeafMaxNotAfterEpoch' "${metadata_file}") + propagation ))"
  now="$(date +%s)"
  ((now >= deadline)) ||
    federation_die "old B01 leaves are not past maximum lifetime plus propagation (${deadline})"
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    assert_cluster_leaf_root "${cluster}" "${new_b01_root}" \
      "${rotation_dir}/issuers/${cluster}/ca-cert.pem"
  done
  for cluster in "${P7_B02_CLUSTERS[@]}"; do
    path="clusters/${cluster}/10-p4-mesh-config.yaml"
    p7_retire_old_root "${worktree}/${path}" "${old_b01_root}" "${new_b01_root}" \
      "p7-${operation_id}-new-only" || federation_die "${cluster} old-root retirement failed"
  done
  revision="$(commit_runtime rotation "p7 ${operation_id}: retire old B01 public root")"
  write_rotation_value retirement-revision "${revision}"
  assert_b02_effective_roots \
    "$(p7_certificate_fingerprint "${b02_root}")" \
    "$(p7_certificate_fingerprint "${new_b01_root}")"
  run_matrix_hook post-old-root-removal "${revision}"
  assert_key_custody
  write_rotation_stage retired
}

rollback_rotation() {
  local cluster
  local path
  local base_revision
  local revision
  require_rotation_state prepared overlap b01-a-rotated b01-b-rotated retired rolled-back
  base_revision="$(jq -r '.runtimeBaseRevision' "${metadata_file}")"
  [[ "${base_revision}" =~ ^[0-9a-f]{40}$ ]] || federation_die 'rotation base revision is invalid'
  for cluster in "${P7_B02_CLUSTERS[@]}"; do
    path="clusters/${cluster}/10-p4-mesh-config.yaml"
    p7_runtime_path_allowed rotation "${path}" || federation_die 'unsafe rotation rollback path'
    federation_git -C "${worktree}" show "${base_revision}:${path}" >"${worktree}/${path}"
  done
  revision="$(commit_runtime rotation "p7 ${operation_id}: rollback B01 public-root overlap")"
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    install_cluster_issuer "${cluster}" "${pki_dir}/b01/${cluster}"
    restart_b01_workloads "${cluster}"
    assert_cluster_leaf_root "${cluster}" "${old_b01_root}" \
      "${pki_dir}/b01/${cluster}/ca-cert.pem"
  done
  assert_b02_effective_roots \
    "$(p7_certificate_fingerprint "${b02_root}")" \
    "$(p7_certificate_fingerprint "${old_b01_root}")"
  run_matrix_hook rollback-restored "${revision}"
  assert_key_custody
  write_rotation_value rollback-revision "${revision}"
  write_rotation_stage rolled-back
}

assert_emergency_path() {
  case "$1" in
    "${state_dir}/p7/emergency/${operation_id}" | \
      "${state_dir}/p7/emergency/${operation_id}"/*) return 0 ;;
    *) federation_die "unsafe emergency state path: $1" ;;
  esac
}

relationship_paths() {
  printf '%s\n' \
    clusters/b01-a/10-p4-mesh-config.yaml \
    clusters/b01-b/10-p4-mesh-config.yaml \
    clusters/b02-a/10-p4-mesh-config.yaml \
    clusters/b02-b/10-p4-mesh-config.yaml \
    clusters/b01-a/20-p3-import.yaml \
    clusters/b01-b/20-p3-import.yaml \
    clusters/b02-a/20-p3-export.yaml \
    clusters/b02-b/20-p3-export.yaml
}

emergency_revoke() {
  local status_file="${emergency_dir}/status"
  local base_file="${emergency_dir}/base-revision"
  local cluster
  local path
  local revision
  require_rotation_state retired
  [[ "${FEDERATION_P7_AUTHZ_EXPECTATION:-}" == grant ]] || \
    federation_die 'emergency relationship proof requires FEDERATION_P7_AUTHZ_EXPECTATION=grant'
  if [[ ! -e "${emergency_dir}" ]]; then
    mkdir -p "${emergency_dir}"
    chmod 0700 "${state_dir}/p7" "${state_dir}/p7/emergency" "${emergency_dir}"
    federation_gitops_current_revision >"${base_file}"
    printf '%s\n' prepared >"${status_file}"
    chmod 0600 "${base_file}" "${status_file}"
  fi
  [[ -s "${status_file}" && -s "${base_file}" ]] ||
    federation_die 'partial emergency incident state exists; preserve it and use a new ID'
  assert_emergency_path "${status_file}"
  [[ "$(<"${status_file}")" == prepared || "$(<"${status_file}")" == revoked ]] ||
    federation_die 'emergency incident is not in a revocable state'
  if [[ "$(<"${status_file}")" == revoked ]]; then
    [[ -s "${emergency_dir}/revoke-revision" ]] || federation_die 'emergency revoke revision is absent'
    revision="$(<"${emergency_dir}/revoke-revision")"
    [[ "$(federation_gitops_current_revision)" == "${revision}" ]] || \
      federation_die 'runtime Git moved after emergency revoke; refusing ambiguous replay'
    run_matrix_hook emergency-relationship-revoked "${revision}"
    federation_log "P7 emergency relationship ${operation_id} is already revoked"
    return
  fi
  for cluster in "${P7_B01_CLUSTERS[@]}"; do
    path="clusters/${cluster}/10-p4-mesh-config.yaml"
    p7_remove_foreign_bindings "${worktree}/${path}" "${P7_B02_TRUST_DOMAIN}" ||
      federation_die "${cluster} emergency B02-root removal failed"
    path="clusters/${cluster}/20-p3-import.yaml"
    p7_runtime_path_allowed relationship "${path}" || federation_die 'unsafe import path'
    rm -f -- "${worktree}/${path}"
  done
  for cluster in "${P7_B02_CLUSTERS[@]}"; do
    path="clusters/${cluster}/10-p4-mesh-config.yaml"
    p7_remove_foreign_bindings "${worktree}/${path}" "${P7_B01_TRUST_DOMAIN}" ||
      federation_die "${cluster} emergency B01-root removal failed"
    path="clusters/${cluster}/20-p3-export.yaml"
    p7_runtime_path_allowed relationship "${path}" || federation_die 'unsafe export path'
    rm -f -- "${worktree}/${path}"
  done
  revision="$(commit_runtime relationship "p7 emergency ${operation_id}: revoke bilateral trust and route relationship")"
  printf '%s\n' "${revision}" >"${emergency_dir}/revoke-revision"
  chmod 0600 "${emergency_dir}/revoke-revision"
  # The exact grant is intentionally untouched. The hook must prove that even a
  # stale allow cannot cross the removed authentication/routing relationship.
  run_matrix_hook emergency-relationship-revoked "${revision}"
  assert_key_custody
  printf '%s\n' revoked >"${status_file}"
}

emergency_recover() {
  local status_file="${emergency_dir}/status"
  local base_file="${emergency_dir}/base-revision"
  local base_revision
  local path
  local revision
  require_rotation_state retired
  [[ "${FEDERATION_P7_AUTHZ_EXPECTATION:-}" == grant ]] || \
    federation_die 'emergency relationship recovery requires FEDERATION_P7_AUTHZ_EXPECTATION=grant'
  [[ -s "${status_file}" && -s "${base_file}" ]] ||
    federation_die 'emergency incident state is absent; revoke first'
  [[ "$(<"${status_file}")" == revoked || "$(<"${status_file}")" == recovered ]] ||
    federation_die 'emergency incident is not recoverable'
  if [[ "$(<"${status_file}")" == recovered ]]; then
    [[ -s "${emergency_dir}/recovery-revision" ]] || federation_die 'emergency recovery revision is absent'
    revision="$(<"${emergency_dir}/recovery-revision")"
    [[ "$(federation_gitops_current_revision)" == "${revision}" ]] || \
      federation_die 'runtime Git moved after emergency recovery; refusing ambiguous replay'
    run_matrix_hook emergency-relationship-recovered "${revision}"
    federation_log "P7 emergency relationship ${operation_id} is already recovered"
    return
  fi
  base_revision="$(<"${base_file}")"
  [[ "${base_revision}" =~ ^[0-9a-f]{40}$ ]] || federation_die 'emergency base revision is invalid'
  while IFS= read -r path; do
    p7_runtime_path_allowed relationship "${path}" || federation_die 'unsafe recovery path'
    federation_git -C "${worktree}" show "${base_revision}:${path}" >"${worktree}/${path}"
  done < <(relationship_paths)
  revision="$(commit_runtime relationship "p7 emergency ${operation_id}: recover exact bilateral trust and routes")"
  run_matrix_hook emergency-relationship-recovered "${revision}"
  assert_key_custody
  printf '%s\n' "${revision}" >"${emergency_dir}/recovery-revision"
  printf '%s\n' recovered >"${status_file}"
  chmod 0600 "${emergency_dir}/recovery-revision" "${status_file}"
}

case "${action}" in
  shorten-demo-ttl) shorten_demo_ttl ;;
  restore-demo-ttl) restore_demo_ttl ;;
  recover-demo-ttl) recover_demo_ttl ;;
  prepare) prepare_rotation ;;
  overlap) apply_overlap ;;
  rotate-b01-a)
    rotate_cluster b01-a overlap b01-a-rotated mixed-chain-b01-a
    ;;
  rotate-b01-b)
    rotate_cluster b01-b b01-a-rotated b01-b-rotated all-new-b01-chains
    ;;
  retire-old) retire_old_root ;;
  rollback) rollback_rotation ;;
  emergency-revoke) emergency_revoke ;;
  emergency-recover) emergency_recover ;;
esac

federation_log "P7 ${action}/${operation_id} completed without rotating B02 or changing a trust-domain name"
