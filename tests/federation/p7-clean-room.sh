#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

FROZEN_BASELINE_SHA='2228362abe9a8c14995b299fffe6e5f58bae6c56'
NUKE_SCRIPT="${ROOT_DIR}/infra/bootstrap/federation/nuke.sh"
current_step='initialization'
baseline_worktree=''
tmp_dir=''
evidence_dir=''
started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

fail() {
  printf 'FAIL P7 clean-room lifecycle: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage: tests/federation/p7-clean-room.sh --plan
       P7_TARGET_SHA=<40-hex> P7_RUN_ID=<immutable-id> \
         tests/federation/p7-clean-room.sh --confirm-clean-room-release

Optional P7_LIFECYCLE_HOOK must be an absolute, non-symlinked executable path.
It is called as: HOOK EVENT STEP RUN_ID TARGET_SHA BASELINE_SHA.
EOF
}

print_plan() {
  cat <<EOF
P7 clean-room lifecycle plan
baseline-sha ${FROZEN_BASELINE_SHA}
target-sha ${P7_TARGET_SHA:-<required-for-execution>}
01 prior-target-nuke: infra/bootstrap/federation/nuke.sh --confirm-exact-federation-target
02 baseline-rollback: make acceptance-phase00; make up; MESH_LOOP_SKIP_HOSTS=1 make demo; NO_COLOR=1 make status; make smoke; make down
03 p1: make federation-preflight; infra/bootstrap/federation/10-kind.sh; make federation-acceptance-p1
04 p2: make federation-pki; make federation-gitops; make federation-in-domain; make federation-acceptance-p2
05 p3: make federation-p3-apply; make federation-acceptance-p3; rollback; re-accept P2; identically reapply/re-accept P3
06 p4: make federation-p4-apply; make federation-acceptance-p4; rollback; re-accept P3; identically reapply/re-accept P4
07 runtime-git: assert old local worktree absent; make federation-management-gitops; assert fresh worktree and four-app acceptance
08 p5-g0: make federation-p5-g0; P5_EXPECTATION=fixtures make federation-acceptance-p5
09 p5-g1: make federation-p5-g1; P5_EXPECTATION=grant make federation-acceptance-p5
10 p5-g2: make federation-p5-g2; P5_EXPECTATION=revoked make federation-acceptance-p5
11 p5-g3: make federation-p5-g3; P5_EXPECTATION=grant make federation-acceptance-p5
12 p5-g4: make federation-p5-g4; P5_EXPECTATION=revoked make federation-acceptance-p5
13 p6: make federation-portal; make federation-acceptance-p6
14 release-boundary: retain the reproduced secure-revoked five-cluster target and require exact non-target Docker-network parity
EOF
}

case "${1:-}" in
  --plan)
    (($# == 1)) || { usage >&2; exit 2; }
    print_plan
    exit 0
    ;;
  --confirm-clean-room-release)
    (($# == 1)) || { usage >&2; exit 2; }
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac

for command_name in awk cmp cp date docker git jq kind make mktemp mv rg rm shasum sort uname; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running

target_sha="${P7_TARGET_SHA:-}"
run_id="${P7_RUN_ID:-}"
baseline_sha="${P7_BASELINE_SHA:-${FROZEN_BASELINE_SHA}}"
hook="${P7_LIFECYCLE_HOOK:-}"

[[ "${target_sha}" =~ ^[0-9a-f]{40}$ ]] || fail 'P7_TARGET_SHA must be an explicit full 40-hex source revision'
[[ "${target_sha}" == "$(git -C "${ROOT_DIR}" rev-parse HEAD)" ]] || fail 'P7_TARGET_SHA does not equal the checked-out target source revision'
[[ "${baseline_sha}" == "${FROZEN_BASELINE_SHA}" ]] || fail "baseline override is not the accepted P0 ref ${FROZEN_BASELINE_SHA}"
git -C "${ROOT_DIR}" cat-file -e "${baseline_sha}^{commit}" || fail 'accepted P0 baseline commit is unavailable locally'
[[ "${run_id}" =~ ^[0-9]{8}T[0-9]{6}Z-p7-[a-z0-9-]+$ ]] || \
  fail 'P7_RUN_ID must match YYYYMMDDTHHMMSSZ-p7-<lowercase-slug>'

if [[ -n "${hook}" ]]; then
  [[ "${hook}" == /* ]] || fail 'P7_LIFECYCLE_HOOK must be an absolute path'
  [[ -f "${hook}" && -x "${hook}" && ! -L "${hook}" ]] || \
    fail 'P7_LIFECYCLE_HOOK must be a non-symlinked executable regular file'
fi

[[ -z "$(git -C "${ROOT_DIR}" status --porcelain --untracked-files=all)" ]] || \
  fail 'target source worktree must be completely clean, including untracked files'

run_hook() {
  local event="$1"
  local step="$2"
  [[ -n "${hook}" ]] || return 0
  "${hook}" "${event}" "${step}" "${run_id}" "${target_sha}" "${baseline_sha}"
}

cleanup() {
  local status=$?
  set +e
  if [[ -n "${baseline_worktree}" ]] && \
    git -C "${ROOT_DIR}" worktree list --porcelain | grep -Fxq "worktree ${baseline_worktree}"; then
    git -C "${ROOT_DIR}" worktree remove --force "${baseline_worktree}" >/dev/null
  fi
  if [[ -n "${tmp_dir}" && -d "${tmp_dir}" ]]; then
    rm -f -- "${tmp_dir}/pre-unrelated-networks" "${tmp_dir}/post-unrelated-networks"
    rmdir "${tmp_dir}" 2>/dev/null || true
  fi
  exit "${status}"
}

on_error() {
  local status=$?
  set +e
  run_hook failure "${current_step}" || true
  printf 'FAIL P7 clean-room lifecycle: step %s exited %s; live state was retained for diagnosis\n' \
    "${current_step}" "${status}" >&2
  exit "${status}"
}

trap cleanup EXIT
trap on_error ERR

run_step() {
  local label="$1"
  local cwd="$2"
  shift 2
  current_step="${label}"
  printf '[mesh-loop] P7 step %s:' "${label}"
  printf ' %q' "$@"
  printf '\n'
  run_hook before-step "${label}"
  (cd "${cwd}" && "$@")
  run_hook after-step "${label}"
}

is_scoped_lifecycle_network() {
  case "$1" in
    mesh-loop-federation-mgmt | \
    mesh-loop-federation-b01-a | \
    mesh-loop-federation-b01-b | \
    mesh-loop-federation-b02-a | \
    mesh-loop-federation-b02-b | \
    mesh-loop-federation-edge-b02-a | \
    mesh-loop-federation-edge-b02-b | \
    mesh-mgmt | mesh-east | mesh-west) return 0 ;;
    *) return 1 ;;
  esac
}

snapshot_unrelated_networks() {
  while IFS= read -r network; do
    [[ -n "${network}" ]] || continue
    is_scoped_lifecycle_network "${network}" || printf '%s\n' "${network}"
  done < <(docker network ls --format '{{.Name}}')
}

assert_clean_runtime_boundary() {
  local clusters
  local network
  clusters="$(kind get clusters 2>/dev/null | sort)"
  [[ -z "${clusters}" ]] || fail "clean-room boundary contains Kind clusters: ${clusters//$'\n'/ }"
  while IFS= read -r network; do
    [[ -n "${network}" ]] || continue
    if is_scoped_lifecycle_network "${network}"; then
      fail "clean-room boundary contains stale lifecycle network ${network}"
    fi
  done < <(docker network ls --format '{{.Name}}')
  [[ ! -e "${ROOT_DIR}/.demo/federation" ]] || fail 'clean-room boundary contains stale .demo/federation state'
}

assert_reproduced_target_boundary() {
  local cluster
  local owner
  for cluster in "${FEDERATION_CLUSTERS[@]}"; do
    federation_target_cluster_conforms "${cluster}" || \
      fail "reproduced target cluster ${cluster} is absent or non-conforming"
    federation_docker_network_exists "$(federation_cluster_network "${cluster}")" || \
      fail "reproduced target network for ${cluster} is absent"
  done
  for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
    federation_docker_network_exists "$(federation_p3_edge_network "${owner}")" || \
      fail "reproduced target edge network for ${owner} is absent"
  done
  [[ -d "${ROOT_DIR}/.demo/federation/runtime-git/worktree/.git" ]] || \
    fail 'reproduced runtime Git worktree is absent'
  [[ -d "${ROOT_DIR}/.demo/federation/evidence" ]] || \
    fail 'reproduced secure-revoked evidence state is absent'
}

run_baseline_cycle() {
  local prefix="$1"
  run_step "${prefix}-acceptance-phase00" "${baseline_worktree}" make acceptance-phase00
  run_step "${prefix}-up" "${baseline_worktree}" make up
  run_step "${prefix}-demo" "${baseline_worktree}" env MESH_LOOP_SKIP_HOSTS=1 make demo
  run_step "${prefix}-status" "${baseline_worktree}" env NO_COLOR=1 make status
  run_step "${prefix}-smoke" "${baseline_worktree}" make smoke
  run_step "${prefix}-down" "${baseline_worktree}" make down
  [[ -z "$(git -C "${baseline_worktree}" status --porcelain --untracked-files=all)" ]] || \
    fail "${prefix} changed the frozen baseline worktree"
  assert_clean_runtime_boundary
}

print_plan
federation_log "P7 run ID: ${run_id}"
federation_log "Frozen target source: ${target_sha}"
federation_log "Frozen ambient rollback baseline: ${baseline_sha}"
run_hook lifecycle-start p7

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/mesh-loop-p7-clean-room.XXXXXX")"
baseline_worktree="${tmp_dir}/baseline"
snapshot_unrelated_networks | sort >"${tmp_dir}/pre-unrelated-networks"

run_step prior-target-nuke "${ROOT_DIR}" "${NUKE_SCRIPT}" --confirm-exact-federation-target
assert_clean_runtime_boundary

run_step baseline-worktree-add "${ROOT_DIR}" git worktree add --detach "${baseline_worktree}" "${baseline_sha}"
[[ "$(git -C "${baseline_worktree}" rev-parse HEAD)" == "${baseline_sha}" ]] || \
  fail 'detached baseline worktree did not resolve to the accepted P0 ref'
run_baseline_cycle baseline-rollback
evidence_dir="$(federation_state_dir)/evidence/${run_id}"
mkdir -p "${evidence_dir}"
chmod 0700 "${evidence_dir}"

run_step p1-preflight "${ROOT_DIR}" make federation-preflight
run_step p1-topology "${ROOT_DIR}" "${ROOT_DIR}/infra/bootstrap/federation/10-kind.sh"
run_step p1-acceptance "${ROOT_DIR}" make federation-acceptance-p1
run_step p2-pki "${ROOT_DIR}" make federation-pki
run_step p2-gitops "${ROOT_DIR}" make federation-gitops
run_step p2-in-domain "${ROOT_DIR}" make federation-in-domain
run_step p2-acceptance "${ROOT_DIR}" make federation-acceptance-p2
run_step p3-apply "${ROOT_DIR}" make federation-p3-apply
run_step p3-acceptance "${ROOT_DIR}" make federation-acceptance-p3
run_step p3-rollback "${ROOT_DIR}" make federation-p3-rollback
run_step p3-rollback-p2-acceptance "${ROOT_DIR}" make federation-acceptance-p2
run_step p3-reapply "${ROOT_DIR}" make federation-p3-apply
run_step p3-reapply-acceptance "${ROOT_DIR}" make federation-acceptance-p3
run_step p4-apply "${ROOT_DIR}" make federation-p4-apply
run_step p4-acceptance "${ROOT_DIR}" make federation-acceptance-p4
run_step p4-rollback "${ROOT_DIR}" make federation-p4-rollback
run_step p4-rollback-p3-acceptance "${ROOT_DIR}" make federation-acceptance-p3
run_step p4-reapply "${ROOT_DIR}" make federation-p4-apply
run_step p4-reapply-acceptance "${ROOT_DIR}" make federation-acceptance-p4

[[ ! -e "${ROOT_DIR}/.demo/federation/runtime-git/worktree" ]] || \
  fail 'old local runtime Git worktree survived the initial exact nuke'
run_step runtime-git-bootstrap "${ROOT_DIR}" make federation-management-gitops
[[ -d "${ROOT_DIR}/.demo/federation/runtime-git/worktree/.git" ]] || \
  fail 'management bootstrap did not create a fresh local runtime Git worktree'
runtime_revision="$(git -C "${ROOT_DIR}/.demo/federation/runtime-git/worktree" rev-parse HEAD)"
[[ "${runtime_revision}" =~ ^[0-9a-f]{40}$ ]] || fail 'fresh runtime Git worktree has no immutable revision'
run_step runtime-git-acceptance "${ROOT_DIR}" make federation-acceptance-management-gitops

run_step p5-g0-apply "${ROOT_DIR}" make federation-p5-g0
run_step p5-g0-acceptance "${ROOT_DIR}" env P5_EXPECTATION=fixtures P5_EVIDENCE_PHASE=P7-G0 make federation-acceptance-p5
run_step p5-g1-apply "${ROOT_DIR}" make federation-p5-g1
run_step p5-g1-acceptance "${ROOT_DIR}" env P5_EXPECTATION=grant P5_EVIDENCE_PHASE=P7-G1 make federation-acceptance-p5
run_step p5-g2-apply "${ROOT_DIR}" make federation-p5-g2
run_step p5-g2-acceptance "${ROOT_DIR}" env P5_EXPECTATION=revoked P5_EVIDENCE_PHASE=P7-G2 make federation-acceptance-p5
run_step p5-g3-apply "${ROOT_DIR}" make federation-p5-g3
run_step p5-g3-acceptance "${ROOT_DIR}" env P5_EXPECTATION=grant P5_EVIDENCE_PHASE=P7-G3 make federation-acceptance-p5
run_step p5-g4-apply "${ROOT_DIR}" make federation-p5-g4
run_step p5-g4-acceptance "${ROOT_DIR}" env P5_EXPECTATION=revoked P5_EVIDENCE_PHASE=P7-G4 make federation-acceptance-p5

run_step p6-portal "${ROOT_DIR}" make federation-portal
run_step p6-acceptance "${ROOT_DIR}" make federation-acceptance-p6
run_hook target-proof-complete p6
assert_reproduced_target_boundary

snapshot_unrelated_networks | sort >"${tmp_dir}/post-unrelated-networks"
if ! cmp -s "${tmp_dir}/pre-unrelated-networks" "${tmp_dir}/post-unrelated-networks"; then
  diff -u "${tmp_dir}/pre-unrelated-networks" "${tmp_dir}/post-unrelated-networks" >&2 || true
  fail 'non-target Docker-network inventory changed across the clean-room release lifecycle'
fi
[[ -z "$(git -C "${ROOT_DIR}" status --porcelain --untracked-files=all)" ]] || \
  fail 'target source worktree changed during the clean-room release lifecycle'

for artifact in p5-gitops-sequence.tsv p6-effective-state.json p6-guided-probes.json; do
  [[ -f "$(federation_state_dir)/evidence/${artifact}" ]] || \
    fail "required final evidence artifact ${artifact} is absent"
  cp "$(federation_state_dir)/evidence/${artifact}" "${evidence_dir}/${artifact}"
  chmod 0600 "${evidence_dir}/${artifact}"
done
artifact_records='[]'
for artifact in p5-gitops-sequence.tsv p6-effective-state.json p6-guided-probes.json; do
  artifact_records="$(jq -c --arg name "${artifact}" \
    --arg sha256 "$(shasum -a 256 "${evidence_dir}/${artifact}" | awk '{print $1}')" \
    '. + [{name:$name,sha256:$sha256}]' <<<"${artifact_records}")"
done
pre_networks="$(jq -Rsc 'split("\n") | map(select(length > 0))' "${tmp_dir}/pre-unrelated-networks")"
post_networks="$(jq -Rsc 'split("\n") | map(select(length > 0))' "${tmp_dir}/post-unrelated-networks")"
jq -n \
  --arg schemaVersion 'mesh-loop.federation.p7-clean-room/v1' \
  --arg runId "${run_id}" --arg targetSha "${target_sha}" \
  --arg baselineSha "${baseline_sha}" --arg runtimeRevision "${runtime_revision}" \
  --arg startedAt "${started_at}" --arg completedAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg hostArchitecture "$(uname -m)" \
  --argjson preUnrelatedNetworks "${pre_networks}" \
  --argjson postUnrelatedNetworks "${post_networks}" \
  --argjson artifacts "${artifact_records}" \
  '{schemaVersion:$schemaVersion,runId:$runId,targetSha:$targetSha,
    baselineSha:$baselineSha,runtimeRevision:$runtimeRevision,
    startedAt:$startedAt,completedAt:$completedAt,hostArchitecture:$hostArchitecture,
    priorTargetNuked:true,ambientBaselineReproven:true,p0ThroughP6Reproduced:true,
    terminalAuthorization:"revoked",targetRetained:true,
    preUnrelatedNetworks:$preUnrelatedNetworks,
    postUnrelatedNetworks:$postUnrelatedNetworks,artifacts:$artifacts,status:"INCOMPLETE"}' \
  >"${evidence_dir}/lifecycle.pending.json"
chmod 0600 "${evidence_dir}/lifecycle.pending.json"
jq '.status = "PASS"' "${evidence_dir}/lifecycle.pending.json" \
  >"${evidence_dir}/lifecycle.final.tmp"
chmod 0600 "${evidence_dir}/lifecycle.final.tmp"
if rg -q -i 'BEGIN ([A-Z]+ )?PRIVATE KEY|client[-_]?key[-_]?data|client[-_]?certificate[-_]?data|["[:space:]]token["[:space:]]*:|bearer[-_]?token|["[:space:]]password["[:space:]]*:|session[-_]?cookie' \
  "${evidence_dir}"; then
  fail 'run-scoped clean-room evidence contains prohibited credential material'
fi

run_hook lifecycle-complete p7
rm -f -- "${evidence_dir}/lifecycle.pending.json"
mv "${evidence_dir}/lifecycle.final.tmp" "${evidence_dir}/lifecycle.json"
printf 'PASS P7 clean-room lifecycle: prior target state was exactly nuked; ambient baseline %s was restored and re-proven; P0-P6 reproduced at %s; secure-revoked five-cluster target retained; non-target inventory preserved\n' \
  "${baseline_sha}" \
  "${target_sha}"
