#!/usr/bin/env bash
set -euo pipefail

# P7 source-only upgrade rehearsal planner.
#
# This file intentionally has no Docker, Helm, Kind, or Kubernetes execution
# path. It validates repository source and prints inert operator instructions.
# The operational rehearsal requires a separately approved change window.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"

P7_KUBERNETES_VERSION='v1.35.0'
P7_PINNED_ISTIO_VERSION='1.30.3'
P7_ADJACENT_ISTIO_VERSION='1.29.6'
P7_ADJACENT_REVISION='p7-1-29-6'
P7_CANARY_ORDER='b01-a b02-a'
P7_SOURCE_RESTART_ORDER='b01-a b01-b'

# Official evidence checked on 2026-08-04:
# - Istio 1.29 supports Kubernetes 1.31 through 1.35.
#   https://istio.io/latest/news/releases/1.29.x/announcing-1.29/
# - Istio 1.30 supports Kubernetes 1.32 through 1.36.
#   https://istio.io/latest/news/releases/1.30.x/announcing-1.30/
# - 1.29.6 is the available supported adjacent patch; 1.31 was preliminary and
#   is intentionally unavailable to this plan.
#   https://istio.io/latest/news/releases/1.29.x/announcing-1.29.6/
# - Canary skew permits a control plane one minor ahead of a data plane, never
#   the reverse. Use a revisioned 1.29.6 control plane for its 1.29.6 proxies.
#   https://istio.io/latest/docs/setup/upgrade/canary/
# - Compatibility versions are useful migration aids, not runtime proof.
#   https://istio.io/latest/docs/setup/additional-setup/compatibility-versions/
# - caCertificates entries bind additional roots to explicit trust domains.
#   https://istio.io/latest/docs/reference/config/istio.mesh.v1alpha1/

usage() {
  printf '%s\n' \
    'usage: 61-upgrade.sh validate|plan' \
    '' \
    'validate  inspect repository source only; never contacts a cluster' \
    'plan      validate, then print the inert P7 operator rehearsal plan' \
    '' \
    'Operational modes are deliberately refused by this source-only planner.'
}

fail() {
  printf 'FAIL P7 upgrade planner: %s\n' "$*" >&2
  exit 1
}

require_literal() {
  local file="$1"
  local literal="$2"
  local reason="$3"
  [[ -f "${file}" ]] || fail "missing source file ${file#"${ROOT_DIR}/"}"
  grep -Fq -- "${literal}" "${file}" || fail "${reason}"
}

artifact_sha256() {
  case "$1" in
    1.29.6:linux-amd64) printf '%s\n' 'dc175d9bc382fa14d7ea1107dc874d256c3f23964c79c257c323a03ad98f3432' ;;
    1.29.6:linux-arm64) printf '%s\n' '963d239d1101c08503d351857321eeb1299ab2349dd91fc8db6c8474c7375c56' ;;
    1.29.6:osx-amd64) printf '%s\n' 'edeef1d18702891c918b8f518777b4ddfe607e1bb25ebf2b73f8cb3bcd8317c1' ;;
    1.29.6:osx-arm64) printf '%s\n' '240329f98b3819ec6840907eeec822f4016c853533de6659c950c167370d162a' ;;
    1.30.3:linux-amd64) printf '%s\n' '55ada076ba1b37af49e8a24e5e539b4abccabdb33894c923279edd293eea3993' ;;
    1.30.3:linux-arm64) printf '%s\n' '926d265818e8ab69de9f81bfe78447c3bc8f4ae32a356a39545b790bfcfd63e5' ;;
    1.30.3:osx-amd64) printf '%s\n' '9a2b70d8257861156336c89bf33251b90cc77924116c10a281d39d996d4f0bac' ;;
    1.30.3:osx-arm64) printf '%s\n' '4d78e3effac3253c9348cef73563af405dc3429bea9536eae98a724ee81761c7' ;;
    *) fail "unsupported or unavailable artifact tuple $1" ;;
  esac
}

validate_source() {
  local common="${ROOT_DIR}/infra/bootstrap/federation/common.sh"
  local bootstrap="${ROOT_DIR}/infra/bootstrap/federation/30-gitops.sh"
  local b01_values="${ROOT_DIR}/gitops/federation/domains/b01/mesh-config/istiod-values.yaml"
  local b02_values="${ROOT_DIR}/gitops/federation/domains/b02/mesh-config/istiod-values.yaml"
  local gateway="${ROOT_DIR}/gitops/federation/domains/b02/mesh-config/eastwest-gateway.yaml"
  local allow="${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b02-authorization/pricing-exact-allow.yaml"
  local p4_gate="${ROOT_DIR}/tests/federation/bound-public-roots.sh"
  local p5_gate="${ROOT_DIR}/tests/federation/exact-authorization.sh"
  local p2_gate="${ROOT_DIR}/tests/federation/in-domain-multicluster.sh"
  local live_runner="${ROOT_DIR}/infra/bootstrap/federation/62-upgrade-canary.sh"
  local live_matrix="${ROOT_DIR}/tests/federation/p7-upgrade-matrix.sh"
  local tuple

  require_literal "${common}" 'FEDERATION_KUBERNETES_VERSION="v1.35.0"' 'repository Kubernetes pin drifted from v1.35.0'
  require_literal "${common}" 'FEDERATION_ISTIO_VERSION="1.30.3"' 'repository Istio pin drifted from 1.30.3'
  require_literal "${bootstrap}" 'helm upgrade --install istiod' 'baseline control-plane install path is absent'
  require_literal "${bootstrap}" 'helm upgrade --install istio-eastwestgateway' 'baseline gateway install path is absent'
  for values in "${b01_values}" "${b02_values}"; do
    require_literal "${values}" 'ISTIO_MULTIROOT_MESH: "true"' "${values#"${ROOT_DIR}/"} lacks ISTIO_MULTIROOT_MESH=true"
    require_literal "${values}" 'PROXY_CONFIG_XDS_AGENT: "true"' "${values#"${ROOT_DIR}/"} lacks PROXY_CONFIG_XDS_AGENT=true"
  done
  require_literal "${gateway}" 'mode: AUTO_PASSTHROUGH' 'AUTO_PASSTHROUGH semantics are absent'
  require_literal "${allow}" 'principals:' 'full source.principals semantics are absent'
  require_literal "${allow}" 'b01.mesh.local/ns/checkout/sa/checkout' 'exact B01 principal drifted'

  require_literal "${p4_gate}" 'proxy-config secret' 'P4 effective SDS inspection is absent'
  require_literal "${p4_gate}" 'SNI drifted' 'P4 outbound SNI inspection is absent'
  require_literal "${p4_gate}" 'SAN pin drifted' 'P4 outbound SAN inspection is absent'
  require_literal "${p4_gate}" 'DownstreamTlsContext' 'P4 pass-through listener inspection is absent'
  require_literal "${p5_gate}" 'proxy-config listener' 'P5 inbound listener/RBAC inspection is absent'
  require_literal "${p5_gate}" 'sibling identity' 'P5 sibling-principal denial is absent'
  require_literal "${p5_gate}" 'wrong-identity denials' 'P5 wrong-principal denial is absent'
  require_literal "${p2_gate}" 'PASS P2 in-domain multicluster' 'in-domain recovery matrix gate is absent'
  require_literal "${live_runner}" "approval_contract='I-approve-live-p7-mixed-version-canary-20260804'" 'live canary lacks an explicit approval contract'
  require_literal "${live_runner}" 'render_effective_mesh_overlay' 'live canary does not preserve effective MeshConfig'
  require_literal "${live_runner}" 'stage_peer_mesh_config' 'live canary does not stage revision-scoped peer MeshConfig'
  require_literal "${live_runner}" 'assert_service_stable' 'live canary does not preserve gateway Service identity'
  require_literal "${live_runner}" 'rollback_on_error' 'live canary lacks bounded automatic restoration'
  require_literal "${live_matrix}" 'assert_remote_endpoint_identity' 'live canary does not prove remote endpoint identity before routes'
  require_literal "${live_matrix}" 'PASS P7 upgrade matrix' 'live version/security matrix is absent'

  for tuple in \
    1.29.6:linux-amd64 1.29.6:linux-arm64 1.29.6:osx-amd64 1.29.6:osx-arm64 \
    1.30.3:linux-amd64 1.30.3:linux-arm64 1.30.3:osx-amd64 1.30.3:osx-arm64; do
    [[ "$(artifact_sha256 "${tuple}")" =~ ^[0-9a-f]{64}$ ]] || fail "invalid SHA-256 for ${tuple}"
  done

  printf 'PASS P7 upgrade source validation: Kubernetes %s; Istio %s<->%s; flags, trust binding, pass-through, exact principal, and live-proof gates remain represented\n' \
    "${P7_KUBERNETES_VERSION}" "${P7_ADJACENT_ISTIO_VERSION}" "${P7_PINNED_ISTIO_VERSION}"
}

print_plan() {
  cat <<'PLAN'
P7 UPGRADE REHEARSAL PLAN — INERT OPERATOR DATA, NOT EXECUTED

Support decision
  Kubernetes: v1.35.0
  Adjacent Istio: 1.29.6 (supported stable patch)
  Pinned/final Istio: 1.30.3
  Excluded: Istio 1.31 (preliminary/unavailable on 2026-08-04)
  Caveat: Spike 4 on 1.30.3 is evidence, not an evergreen guarantee.

Hard stops
  BLOCK if a root/intermediate rotation is active or overlap roots exist.
  BLOCK if any archive is unavailable or its SHA-256 differs from the table.
  BLOCK if the disposable clone is not Kubernetes v1.35.0.
  BLOCK if the live state is not exactly P4 or P5; those gate inventories are
  mutually exclusive and the operator must select the matching gate.
  BLOCK on trustDomainAliases, missing bound foreign roots, missing exact
  source.principals semantics, or a missing required experimental flag.

Artifact SHA-256 pins
  1.29.6 linux-amd64 dc175d9bc382fa14d7ea1107dc874d256c3f23964c79c257c323a03ad98f3432
  1.29.6 linux-arm64 963d239d1101c08503d351857321eeb1299ab2349dd91fc8db6c8474c7375c56
  1.29.6 osx-amd64   edeef1d18702891c918b8f518777b4ddfe607e1bb25ebf2b73f8cb3bcd8317c1
  1.29.6 osx-arm64   240329f98b3819ec6840907eeec822f4016c853533de6659c950c167370d162a
  1.30.3 linux-amd64 55ada076ba1b37af49e8a24e5e539b4abccabdb33894c923279edd293eea3993
  1.30.3 linux-arm64 926d265818e8ab69de9f81bfe78447c3bc8f4ae32a356a39545b790bfcfd63e5
  1.30.3 osx-amd64   9a2b70d8257861156336c89bf33251b90cc77924116c10a281d39d996d4f0bac
  1.30.3 osx-arm64   4d78e3effac3253c9348cef73563af405dc3429bea9536eae98a724ee81761c7

Serial sequence
  00. Freeze Git SHA, create a disposable clone, record tool/image versions,
      verify both archives by SHA-256, and run istioctl x precheck.
  10. Source-only recovery: restart full nodes b01-a then b01-b. After each is
      Ready, restore only approved peer/edge network attachments. Roll control
      and gateway, then exact source workloads:
        b01-a: checkout, checkout-client, checkout-sibling-client,
               checkout-wrong-client
        b01-b: checkout, checkout-client, checkout-sibling-client,
               checkout-wrong-client
      Inspect and run the selected full matrix before version work.
  20. Canary b01-a only: install revision p7-1-29-6, move its gateway and exact
      workloads to revisioned 1.29.6, and leave b01-b pinned at 1.30.3. The
      revisioned Istiod receives the accepted effective MeshConfig, including
      its bound foreign root. Because revisioned remote discovery reads the
      same revision-named MeshConfig on its peer, stage an exact, run-owned
      p7-1-29-6 MeshConfig copy on b01-b without moving its control/data plane.
      Prove endpointz reports the b01.mesh.local peer service account before
      routes. The existing gateway Helm release is switched in place; its
      Service UID, ClusterIP, and LoadBalancer IP may not change. Inspect and
      run the full matrix. Stop on any failure.
  30. Canary b02-a only: repeat serially; leave b02-b pinned at 1.30.3.
      This is exactly one mixed-version canary per domain. Inspect and matrix.
  40. Forward b01-a to pinned 1.30.3: move gateway/workloads to the baseline,
      prove them Ready/effective, then remove its 1.29.6 revision. Matrix.
  50. Forward b02-a to pinned 1.30.3, prove it, remove its revision, matrix.
      All four workload clusters must finish on 1.30.3.

Required evidence after every serial step
  - ISTIO_MULTIROOT_MESH=true in the selected Istiod revision.
  - PROXY_CONFIG_XDS_AGENT=true in effective workload proxy metadata.
  - MeshConfig.caCertificates has the exact foreign root bound only to the
    explicit foreign trust domain; trustDomainAliases is absent.
  - A pinned peer carries only the exact run-owned revision MeshConfig while
    its domain canary is active; endpointz binds its remote endpoint to the
    exact business-domain SPIFFE service account.
  - SDS has exactly the accepted local and foreign roots.
  - B01 outbound clusters retain workload/ROOTCA SDS, exact SNI, exact B02 SAN,
    and only the declared B02 gateway endpoint.
  - B02 inbound 15006 trust matchers and RBAC contain only the selected exact
    principal in grant state; sibling and wrong principals remain absent.
  - B02 :15443 retains tls_inspector plus tcp_proxy and has no
    DownstreamTlsContext or HTTP connection manager.
  - Run in-domain routes plus the matching P4 or P5 matrix. For P5, record the
    explicit fixtures, grant, or revoked expectation; never infer it.

Operator command templates (data only)
  SOURCE-RESTART <b01-a|b01-b> --node --control --gateway --exact-workloads
  CANARY-INSTALL b01-a --istio 1.29.6 --revision p7-1-29-6
  CANARY-INSTALL b02-a --istio 1.29.6 --revision p7-1-29-6
  FORWARD b01-a --from 1.29.6 --to 1.30.3 --remove-revision p7-1-29-6
  FORWARD b02-a --from 1.29.6 --to 1.30.3 --remove-revision p7-1-29-6

Execution boundary
  The separate 62-upgrade-canary.sh runner implements these templates, but its
  rehearse and restore modes refuse before cluster access unless the explicit
  approved change-window token is present. This planner never executes it.

Rollback commands (data only; execute only in the approved change window)
  RESTORE b01-a --gateway-and-workloads 1.30.3 --remove-revision p7-1-29-6
  RESTORE b02-a --gateway-and-workloads 1.30.3 --remove-revision p7-1-29-6
  VERIFY --clusters 'b01-a b01-b b02-a b02-b' --exact-version 1.30.3
  VERIFY --effective-security --full-matrix --fail-closed

Idempotency and completion
  A repeated plan/validation is read-only. Operational reconciliation must skip
  an already exact target, reject unknown revisions, and always re-run effective
  inspections. Completion requires every data plane at 1.30.3, no p7-1-29-6
  control plane/webhook or staged peer MeshConfig, unchanged
  roots/bundles/policies, and a passing matrix.
PLAN
}

mode="${1:-}"
case "${mode}" in
  validate) validate_source ;;
  plan) validate_source; print_plan ;;
  -h | --help) usage ;;
  '') usage >&2; exit 2 ;;
  *)
    printf 'REFUSED P7 upgrade planner: operational mode %q is unavailable; use validate or plan\n' "${mode}" >&2
    exit 64
    ;;
esac
