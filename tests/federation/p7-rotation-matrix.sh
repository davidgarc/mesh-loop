#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=../../infra/bootstrap/federation/gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

fail() { printf 'FAIL P7 rotation matrix: %s\n' "$*" >&2; exit 1; }

for command_name in base64 git jq kubectl openssl rg sed sort; do
  federation_require_cmd "${command_name}"
done

stage="${1:-}"
case "${stage}" in
  overlap-old-leaves | mixed-chain-b01-a | all-new-b01-chains | \
    post-old-root-removal | rollback-restored | \
    emergency-relationship-revoked | emergency-relationship-recovered) ;;
  *) fail "unknown matrix stage ${stage:-empty}" ;;
esac

runtime_revision="${P7_RUNTIME_REVISION:-}"
old_root="${P7_OLD_B01_ROOT_CERT:-}"
new_root="${P7_NEW_B01_ROOT_CERT:-}"
authz_expectation="${FEDERATION_P7_AUTHZ_EXPECTATION:-revoked}"
[[ "${runtime_revision}" =~ ^[0-9a-f]{40}$ ]] || fail 'P7_RUNTIME_REVISION is not an immutable Git SHA'
[[ "$(federation_gitops_current_revision)" == "${runtime_revision}" ]] || \
  fail 'runtime Git revision changed before matrix execution'
case "${authz_expectation}" in grant | revoked) ;; *) fail 'authorization expectation must be grant or revoked' ;; esac
[[ -f "${old_root}" && ! -L "${old_root}" ]] || fail 'old B01 public root is absent or a symlink'
[[ -f "${new_root}" && ! -L "${new_root}" ]] || fail 'new B01 public root is absent or a symlink'
b02_root="$(federation_state_dir)/pki/b02/root-cert.pem"
[[ -f "${b02_root}" && ! -L "${b02_root}" ]] || fail 'B02 public root is absent or a symlink'

fingerprint() {
  openssl x509 -in "$1" -noout -fingerprint -sha256 |
    sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]'
}

root_set() {
  local cert
  for cert in "$@"; do fingerprint "${cert}"; done | sort -u | tr '\n' ' '
}

run_authorization_matrix() {
  local a_root="$1"
  local b_root="$2"
  shift 2
  local b02_roots=("$@")
  P5_EXPECTED_ROOT_SET_B01_A="$(root_set "${a_root}" "${b02_root}")" \
  P5_EXPECTED_ROOT_SET_B01_B="$(root_set "${b_root}" "${b02_root}")" \
  P5_EXPECTED_ROOT_SET_B02_A="$(root_set "${b02_root}" "${b02_roots[@]}")" \
  P5_EXPECTED_ROOT_SET_B02_B="$(root_set "${b02_root}" "${b02_roots[@]}")" \
  P5_EXPECTATION="${authz_expectation}" \
  P5_EVIDENCE_PHASE="P7-${stage}" \
    "${ROOT_DIR}/tests/federation/exact-authorization.sh"
}

pod_for() {
  kubectl --context "kind-$1" -n "$2" get pod -l "$3" -o jsonpath='{.items[0].metadata.name}'
}

assert_emergency_relationship_absent() {
  local cluster
  local caller
  local caller_ns
  local destination
  local destination_ns
  local host
  local output
  local owner
  local source
  local status
  local vip
  local before
  local after
  local audit_dir
  [[ "${authz_expectation}" == grant ]] || \
    fail 'emergency relationship proof requires a deliberately stale exact grant'

  for cluster in b01-a b01-b; do
    mesh="$(kubectl --context "kind-${cluster}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
    ! grep -Fq 'caCertificates:' <<<"${mesh}" || fail "${cluster} retained B02 public trust"
    [[ "$(kubectl --context "kind-${cluster}" -n checkout get serviceentry,destinationrule -l mesh-loop.dev/work-package=p3 -o json | jq '.items | length')" == 0 ]] || \
      fail "${cluster} retained a P3 import"
  done
  for owner in b02-a b02-b; do
    mesh="$(kubectl --context "kind-${owner}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
    ! grep -Fq 'caCertificates:' <<<"${mesh}" || fail "${owner} retained B01 public trust"
    kubectl --context "kind-${owner}" -n pricing get authorizationpolicy \
      pricing-allow-exact-b01-checkout >/dev/null || fail "${owner} stale exact grant is absent"
    [[ "$(kubectl --context "kind-${owner}" get configmap,service,ipaddresspool,l2advertisement -A -l mesh-loop.dev/work-package=p3 -o json | jq '.items | length')" == 0 ]] || \
      fail "${owner} retained a P3 export"
  done

  audit_dir="$(mktemp -d "${TMPDIR:-/tmp}/mesh-loop-p7-emergency.XXXXXX")"
  trap 'case "${audit_dir}" in "${TMPDIR:-/tmp}"/mesh-loop-p7-emergency.*) rm -rf -- "${audit_dir}" ;; esac' EXIT
  for owner in b02-a b02-b; do
    for destination_ns in pricing pricing-negative; do
      destination="$(pod_for "${owner}" "${destination_ns}" "app=${destination_ns}")"
      kubectl --context "kind-${owner}" -n "${destination_ns}" logs "${destination}" -c echo \
        >"${audit_dir}/${owner}-${destination_ns}-before.log" 2>/dev/null || true
    done
  done

  for source in b01-a b01-b; do
    for owner in b02-a b02-b; do
      case "${owner}" in
        b02-a) vip=240.20.0.1; host=pricing-b02-a.pricing.svc.cluster.local ;;
        b02-b) vip=240.20.0.2; host=pricing-b02-b.pricing.svc.cluster.local ;;
      esac
      caller_index=0
      for caller_ns in checkout checkout checkout-wrong; do
        case "${caller_ns}:$((++caller_index))" in
          checkout:1) caller="$(pod_for "${source}" checkout app=checkout-client)" ;;
          checkout:2) caller="$(pod_for "${source}" checkout app=checkout-sibling-client)" ;;
          checkout-wrong:3) caller="$(pod_for "${source}" checkout-wrong app=checkout-wrong-client)" ;;
        esac
        set +e
        output="$(kubectl --context "kind-${source}" -n "${caller_ns}" exec "${caller}" -c curl -- \
          curl --silent --show-error --max-time 8 --resolve "${host}:80:${vip}" \
          --write-out $'\nHTTP_CODE=%{http_code}\n' "http://${host}/" 2>&1)"
        status=$?
        set -e
        ! grep -Fq 'HTTP_CODE=200' <<<"${output}" || fail "${source}/${caller_ns}->${owner} crossed revoked relationship"
        ! grep -Eq '"cluster":"b02-[ab]"' <<<"${output}" || fail "${source}/${caller_ns}->${owner} reached a B02 application"
        printf '%s/%s -> %s relationship=revoked curl=%s\n' "${source}" "${caller_ns}" "${owner}" "${status}"
      done
      case "${owner}" in
        b02-a) vip=240.20.0.3; host=pricing-negative-b02-a.pricing-negative.svc.cluster.local ;;
        b02-b) vip=240.20.0.4; host=pricing-negative-b02-b.pricing-negative.svc.cluster.local ;;
      esac
      caller="$(pod_for "${source}" checkout app=checkout-client)"
      set +e
      output="$(kubectl --context "kind-${source}" -n checkout exec "${caller}" -c curl -- \
        curl --silent --show-error --max-time 8 --resolve "${host}:80:${vip}" \
        --write-out $'\nHTTP_CODE=%{http_code}\n' "http://${host}/" 2>&1)"
      status=$?
      set -e
      ! grep -Fq 'HTTP_CODE=200' <<<"${output}" || fail "${source}/checkout->${owner}/negative crossed revoked relationship"
      ! grep -Eq '"cluster":"b02-[ab]"' <<<"${output}" || fail "${source}/checkout->${owner}/negative reached a B02 application"
      printf '%s/checkout -> %s/negative relationship=revoked curl=%s\n' "${source}" "${owner}" "${status}"
    done
  done

  for owner in b02-a b02-b; do
    for destination_ns in pricing pricing-negative; do
      destination="$(pod_for "${owner}" "${destination_ns}" "app=${destination_ns}")"
      kubectl --context "kind-${owner}" -n "${destination_ns}" logs "${destination}" -c echo \
        >"${audit_dir}/${owner}-${destination_ns}-after.log" 2>/dev/null || true
      before="${audit_dir}/${owner}-${destination_ns}-before.log"
      after="${audit_dir}/${owner}-${destination_ns}-after.log"
      cmp -s "${before}" "${after}" || fail "${owner}/${destination_ns} application received revoked-relationship traffic"
    done
  done
  trap - EXIT
  rm -rf -- "${audit_dir}"
  printf 'PASS P7 emergency relationship matrix: both public-root directions and exact imports/exports absent; stale grant retained; 16 paths failed closed before B02 applications\n'
}

case "${stage}" in
  overlap-old-leaves)
    run_authorization_matrix "${old_root}" "${old_root}" "${old_root}" "${new_root}"
    ;;
  mixed-chain-b01-a)
    run_authorization_matrix "${new_root}" "${old_root}" "${old_root}" "${new_root}"
    ;;
  all-new-b01-chains)
    run_authorization_matrix "${new_root}" "${new_root}" "${old_root}" "${new_root}"
    ;;
  post-old-root-removal | emergency-relationship-recovered)
    run_authorization_matrix "${new_root}" "${new_root}" "${new_root}"
    ;;
  rollback-restored)
    run_authorization_matrix "${old_root}" "${old_root}" "${old_root}"
    ;;
  emergency-relationship-revoked)
    assert_emergency_relationship_absent
    ;;
esac
