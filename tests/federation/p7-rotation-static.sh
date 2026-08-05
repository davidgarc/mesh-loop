#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"
# shellcheck source=../../infra/bootstrap/federation/p7-rotation-lib.sh
source "${ROOT_DIR}/infra/bootstrap/federation/p7-rotation-lib.sh"

fail() {
  printf 'FAIL P7 rotation static: %s\n' "$*" >&2
  exit 1
}

for command_name in bash git openssl rg sed yq; do
  command -v "${command_name}" >/dev/null 2>&1 || fail "missing ${command_name}"
done

rotation='infra/bootstrap/federation/60-rotation.sh'
library='infra/bootstrap/federation/p7-rotation-lib.sh'
matrix='tests/federation/p7-rotation-matrix.sh'
bash -n "${rotation}" || fail 'rotation shell syntax failed'
bash -n "${library}" || fail 'rotation library shell syntax failed'
bash -n "${matrix}" || fail 'rotation matrix shell syntax failed'
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck "${rotation}" "${library}" "${BASH_SOURCE[0]}" || fail 'shellcheck failed'
fi

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/mesh-loop-p7-static.XXXXXX")"
cleanup() {
  case "${tmp_dir}" in
    "${TMPDIR:-/tmp}"/mesh-loop-p7-static.*) rm -rf -- "${tmp_dir}" ;;
    *) fail "unsafe temporary path: ${tmp_dir}" ;;
  esac
}
trap cleanup EXIT

for name in old new b02; do
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -sha256 -days 2 \
    -subj "/CN=p7-${name}-root" -addext 'basicConstraints=critical,CA:true,pathlen:1' \
    -addext 'keyUsage=critical,keyCertSign,cRLSign' \
    -keyout "${tmp_dir}/${name}-key.pem" -out "${tmp_dir}/${name}.pem" \
    >/dev/null 2>&1
done

render_mesh_config() {
  local root="$1"
  local trust_domain="$2"
  local output="$3"
  {
    printf '%s\n' \
      'apiVersion: v1' \
      'kind: ConfigMap' \
      'metadata:' \
      '  name: istio' \
      '  namespace: istio-system' \
      'data:' \
      '  mesh: |' \
      '    trustDomain: local.mesh.local' \
      '    caCertificates:' \
      '      - pem: |'
    sed 's/^/          /' "${root}"
    printf '%s\n' '        trustDomains:' "          - ${trust_domain}"
  } >"${output}"
}

if p7_require_id '../escape'; then fail 'unsafe operation ID was accepted'; fi
p7_require_id 'rotation-20260804' || fail 'safe operation ID was rejected'
if p7_assert_rotation_path /state rotation-20260804 /state/pki/rotations/b02/rotation-20260804; then
  fail 'B02 rotation path was accepted'
fi
p7_assert_rotation_path /state rotation-20260804 \
  /state/pki/rotations/b01/rotation-20260804/issuers/b01-a || fail 'exact B01 path rejected'
if p7_assert_rotation_path /state rotation-20260804 \
  /state/pki/rotations/b01/rotation-20260804/../../b02; then
  fail 'non-normalized rotation path was accepted'
fi
if p7_runtime_path_allowed rotation clusters/b01-a/10-p4-mesh-config.yaml; then
  fail 'rotation scope accepted a B01 mesh mutation'
fi
p7_runtime_path_allowed rotation clusters/b02-a/10-p4-mesh-config.yaml ||
  fail 'rotation scope rejected exact B02 validator path'
if p7_runtime_path_allowed ttl clusters/b02-a/40-p5-negative-destination.yaml; then
  fail 'TTL scope accepted a B02 manifest'
fi
p7_runtime_path_allowed ttl clusters/b01-a/40-p5-negative-callers.yaml ||
  fail 'TTL scope rejected the exact B01-A caller manifest'
if p7_runtime_path_allowed relationship clusters/b02-a/50-p5-pricing-exact-allow.yaml; then
  fail 'relationship scope accepted an authorization mutation'
fi

mesh="${tmp_dir}/mesh.yaml"
render_mesh_config "${tmp_dir}/old.pem" "${P7_B01_TRUST_DOMAIN}" "${mesh}"
old_fp="$(p7_certificate_fingerprint "${tmp_dir}/old.pem")"
new_fp="$(p7_certificate_fingerprint "${tmp_dir}/new.pem")"
p7_assert_exact_mesh_bindings "${mesh}" "${P7_B01_TRUST_DOMAIN}" "${old_fp}" ||
  fail 'valid old-root binding was rejected'
p7_add_root_overlap "${mesh}" "${tmp_dir}/old.pem" "${tmp_dir}/new.pem" \
  p7-test-overlap "$(git rev-parse HEAD)" || fail 'safe overlap render failed'
p7_assert_exact_mesh_bindings "${mesh}" "${P7_B01_TRUST_DOMAIN}" "${old_fp}" "${new_fp}" ||
  fail 'old/new overlap is not exact'
[[ "$(yq eval -r '.metadata.annotations."mesh-loop.dev/p7-owner"' "${mesh}")" == \
  "${P7_OWNER}" ]] || fail 'overlap lacks exact PKI owner'
for annotation in p7-old-root-sha256 p7-new-root-sha256 \
  p7-old-root-not-before p7-old-root-not-after p7-new-root-not-before p7-new-root-not-after \
  p7-bundle-version p7-source-revision; do
  [[ "$(yq eval -r ".metadata.annotations.\"mesh-loop.dev/${annotation}\"" "${mesh}")" != null ]] ||
    fail "overlap lacks ${annotation}"
done
overlap_hash="$(openssl dgst -sha256 "${mesh}")"
p7_add_root_overlap "${mesh}" "${tmp_dir}/old.pem" "${tmp_dir}/new.pem" \
  p7-test-overlap "$(git rev-parse HEAD)" || fail 'idempotent overlap failed'
[[ "$(openssl dgst -sha256 "${mesh}")" == "${overlap_hash}" ]] ||
  fail 'idempotent overlap changed the render'

unsafe="${tmp_dir}/unsafe.yaml"
cp "${mesh}" "${unsafe}"
yq eval -i '.data.mesh |= (from_yaml | .trustDomainAliases = ["b02.mesh.local"] | to_yaml)' \
  "${unsafe}"
unsafe_hash="$(openssl dgst -sha256 "${unsafe}")"
if p7_retire_old_root "${unsafe}" "${tmp_dir}/old.pem" "${tmp_dir}/new.pem" p7-test-new; then
  fail 'retirement accepted a trust-domain alias'
fi
[[ "$(openssl dgst -sha256 "${unsafe}")" == "${unsafe_hash}" ]] ||
  fail 'rejected retirement mutated its input'

p7_retire_old_root "${mesh}" "${tmp_dir}/old.pem" "${tmp_dir}/new.pem" p7-test-new ||
  fail 'safe old-root retirement failed'
p7_assert_exact_mesh_bindings "${mesh}" "${P7_B01_TRUST_DOMAIN}" "${new_fp}" ||
  fail 'retired bundle did not retain only the new root'
retired_hash="$(openssl dgst -sha256 "${mesh}")"
p7_retire_old_root "${mesh}" "${tmp_dir}/old.pem" "${tmp_dir}/new.pem" p7-test-new ||
  fail 'idempotent retirement failed'
[[ "$(openssl dgst -sha256 "${mesh}")" == "${retired_hash}" ]] ||
  fail 'idempotent retirement changed the render'

b01_mesh="${tmp_dir}/b01-mesh.yaml"
render_mesh_config "${tmp_dir}/b02.pem" "${P7_B02_TRUST_DOMAIN}" "${b01_mesh}"
p7_remove_foreign_bindings "${b01_mesh}" "${P7_B02_TRUST_DOMAIN}" ||
  fail 'B01 emergency foreign-root removal failed'
[[ "$(p7_mesh_binding_count "${b01_mesh}")" == '0' ]] ||
  fail 'B01 emergency removal retained a foreign root'
p7_remove_foreign_bindings "${b01_mesh}" "${P7_B02_TRUST_DOMAIN}" ||
  fail 'idempotent emergency removal failed'
p7_remove_foreign_bindings "${mesh}" "${P7_B01_TRUST_DOMAIN}" ||
  fail 'B02 emergency foreign-root removal failed'
[[ "$(p7_mesh_binding_count "${mesh}")" == '0' ]] ||
  fail 'B02 emergency removal retained a foreign root'

grep -Fq 'rotate_cluster b01-a overlap b01-a-rotated mixed-chain-b01-a' "${rotation}" ||
  fail 'b01-a is not the first issuer rotation'
grep -Fq 'rotate_cluster b01-b b01-a-rotated b01-b-rotated all-new-b01-chains' \
  "${rotation}" || fail 'b01-b is not gated on b01-a completion'
grep -Fq 'oldLeafMaxNotAfterEpoch' "${rotation}" ||
  fail 'old leaf lifetime is not a retirement gate'
grep -Fq 'DEFAULT_WORKLOAD_CERT_TTL' "${rotation}" ||
  fail 'bounded demo TTL issuance path is absent'
grep -Fq 'MAX_WORKLOAD_CERT_TTL' "${rotation}" ||
  fail 'bounded demo maximum certificate TTL is absent'
grep -Fq 'SECRET_TTL' "${rotation}" ||
  fail 'bounded Istio-agent certificate request TTL is absent'
grep -Fq '40-p5-negative-callers.yaml' "${rotation}" ||
  fail 'Argo-owned caller TTL reconciliation is absent'
grep -Fq 'recover_demo_ttl' "${rotation}" ||
  fail 'interrupted rehearsal TTL has no exact recovery path'
grep -Fq 'did not converge to exactly one Ready proxy pod' "${rotation}" ||
  fail 'native sidecar overlap is not gated before expiry proof'
grep -Fq 'max_epoch >= now + 20 * 60 * 60' "${rotation}" ||
  fail 'normal certificate lifetime restoration is not proved'
grep -Fq 'deployment/istio-eastwestgateway' "${rotation}" ||
  fail 'gateway leaf rotation is absent'
grep -Fq 'istio-system:istio=eastwestgateway:eastwestgateway' "${rotation}" ||
  fail 'gateway leaf expiry and issuer proof is absent'
grep -Fq 'FEDERATION_P7_MATRIX_HOOK' "${rotation}" ||
  fail 'mixed/post-removal matrix hook is absent'
grep -Fq 'tests/federation/p7-rotation-matrix.sh' "${rotation}" ||
  fail 'matrix hook is not pinned to the exact tracked live-test path'
grep -Fq 'emergency-relationship-revoked' "${rotation}" ||
  fail 'emergency relationship denial hook is absent'
grep -Fq 'requires FEDERATION_P7_AUTHZ_EXPECTATION=grant' "${rotation}" ||
  fail 'emergency proof does not require a deliberately stale grant'
grep -Fq 'assert_key_custody' "${rotation}" || fail 'key-custody gate is absent'
grep -Fq 'umask 077' "${rotation}" || fail 'private rotation state lacks a restrictive umask'
if rg -n '50-p5-pricing-exact-allow|b02/root-key.pem|issuers/b02' "${rotation}" "${library}"; then
  fail 'P7 rotates B02 or mutates the stale exact grant'
fi
if rg -n 'kind-mgmt.*(apply|create|patch).*secret|worktree.*(root-key|ca-key)' \
  "${rotation}" "${library}"; then
  fail 'P7 can place private issuer material in mgmt or runtime Git'
fi

for required in \
  'overlap-old-leaves' 'mixed-chain-b01-a' 'all-new-b01-chains' \
  'post-old-root-removal' 'rollback-restored' \
  'emergency-relationship-revoked' 'emergency-relationship-recovered' \
  'P5_EXPECTED_ROOT_SET_B01_A' 'P5_EXPECTED_ROOT_SET_B02_A' \
  '16 paths failed closed before B02 applications'; do
  grep -Fq "${required}" "${matrix}" || fail "live rotation matrix omits ${required}"
done

git diff --check -- "${rotation}" "${library}" "${matrix}" "${BASH_SOURCE[0]}" ||
  fail 'P7 patch has whitespace errors'
printf 'PASS P7 rotation static: B01-only old/new overlap; bounded real-TTL rehearsal; workload and gateway leaf rotation; lifetime-gated retirement; exact seven-stage live matrix; stale-grant emergency revoke/recovery; idempotent guards; no authorization or private-key widening\n'
