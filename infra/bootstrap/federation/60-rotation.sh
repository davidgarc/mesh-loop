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
  prepare | overlap | rotate-b01-a | rotate-b01-b | retire-old | rollback | \
    emergency-revoke | emergency-recover) ;;
  *)
    federation_die \
      'usage: 60-rotation.sh prepare|overlap|rotate-b01-a|rotate-b01-b|retire-old|rollback|emergency-revoke|emergency-recover ID'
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
  local label="$3"
  local destination="$4"
  local pod
  local chain
  pod="$(kubectl --context "kind-${cluster}" -n "${namespace}" get pod -l "app=${label}" \
    -o jsonpath='{.items[0].metadata.name}')"
  chain="$("${istioctl}" --context "kind-${cluster}" proxy-config secret \
    "${pod}.${namespace}" -o json | jq -r \
    '.dynamicActiveSecrets[]? | select(.name == "default") | .secret.tlsCertificate.certificateChain.inlineBytes' | \
    base64 --decode)"
  [[ -n "${chain}" && "${chain}" != *'PRIVATE KEY'* ]] ||
    federation_die "${cluster}/${namespace}/${label} public leaf chain is absent or unsafe"
  printf '%s\n' "${chain}" >"${destination}"
  chmod 0600 "${destination}"
  openssl x509 -in "${destination}" -noout >/dev/null ||
    federation_die "${cluster}/${namespace}/${label} leaf certificate is invalid"
}

prepare_rotation() {
  local cluster
  local leaf
  local max_epoch=0
  local epoch
  local intermediates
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
    for leaf in checkout:checkout checkout:checkout-client \
      checkout:checkout-sibling-client checkout-wrong:checkout-wrong-client; do
      namespace="${leaf%%:*}"
      label="${leaf##*:}"
      destination="${rotation_dir}/old-leaves/${cluster}-${label}.pem"
      extract_leaf_certificate "${cluster}" "${namespace}" "${label}" "${destination}"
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
  for deployment in checkout checkout-client checkout-sibling-client; do
    kubectl --context "${context}" -n checkout rollout restart "deployment/${deployment}" >/dev/null
  done
  kubectl --context "${context}" -n checkout-wrong rollout restart \
    deployment/checkout-wrong-client >/dev/null
  for deployment in checkout checkout-client checkout-sibling-client; do
    kubectl --context "${context}" -n checkout rollout status "deployment/${deployment}" \
      --timeout=240s >/dev/null
  done
  kubectl --context "${context}" -n checkout-wrong rollout status \
    deployment/checkout-wrong-client --timeout=240s >/dev/null
}

assert_cluster_leaf_root() {
  local cluster="$1"
  local root="$2"
  local issuer="$3"
  local leaf
  local namespace
  local label
  local audit
  audit="$(mktemp "${TMPDIR:-/tmp}/mesh-loop-p7-leaf.XXXXXX")"
  for leaf in checkout:checkout checkout:checkout-client \
    checkout:checkout-sibling-client checkout-wrong:checkout-wrong-client; do
    namespace="${leaf%%:*}"
    label="${leaf##*:}"
    extract_leaf_certificate "${cluster}" "${namespace}" "${label}" "${audit}"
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
  [[ -s "${status_file}" && -s "${base_file}" ]] ||
    federation_die 'emergency incident state is absent; revoke first'
  [[ "$(<"${status_file}")" == revoked || "$(<"${status_file}")" == recovered ]] ||
    federation_die 'emergency incident is not recoverable'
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
