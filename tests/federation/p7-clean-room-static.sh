#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
nuke="${ROOT_DIR}/infra/bootstrap/federation/nuke.sh"
lifecycle="${ROOT_DIR}/tests/federation/p7-clean-room.sh"
validator="${ROOT_DIR}/tests/federation/validate-evidence.sh"

fail() {
  printf 'FAIL P7 clean-room static: %s\n' "$*" >&2
  exit 1
}

bash -n "${nuke}"
bash -n "${lifecycle}"
bash -n "${validator}"

nuke_plan="$(bash "${nuke}" --plan)"
for required in \
  'mgmt b01-a b01-b b02-a b02-b' \
  'mesh-loop-federation-edge-b02-a mesh-loop-federation-edge-b02-b' \
  '.demo/federation' \
  'docs/evidence/federation' \
  'Retired legacy clusters east/west'; do
  grep -Fq "${required}" <<<"${nuke_plan}" || fail "nuke plan omits ${required}"
done

for required in \
  'refusing ambiguous state path' \
  'refusing to traverse symlinked .demo parent' \
  'refusing to remove tracked content below .demo/federation' \
  'refusing ambiguous cluster' \
  'refusing ambiguous network' \
  'snapshot_non_target_clusters' \
  'snapshot_non_target_networks' \
  'non-target Kind inventory changed' \
  'non-target Docker-network inventory changed' \
  'target container ${container} survived scoped teardown' \
  'HEAD:docs/evidence/federation' \
  'infra/bootstrap/federation/down.sh' \
  'rm -rf -- "${state_dir}"'; do
  grep -Fq "${required}" "${nuke}" || fail "nuke source omits guard ${required}"
done

if grep -Eq 'infra/bootstrap/(down|nuke)\.sh|make (down|nuke)' "${nuke}"; then
  fail 'target nuke invokes a retired ambient lifecycle command'
fi

lifecycle_plan="$(bash "${lifecycle}" --plan)"
for required in \
  'make federation-p7-static' \
  'infra/bootstrap/federation/10-kind.sh' \
  'make federation-acceptance-p1' \
  'make federation-pki' \
  'make federation-gitops' \
  'make federation-in-domain' \
  'make federation-acceptance-p2' \
  'make federation-acceptance-p3' \
  'rollback; re-accept P2' \
  'make federation-acceptance-p4' \
  'rollback; re-accept P3' \
  'make federation-management-gitops' \
  'P5_EXPECTATION=fixtures' \
  'P5_EXPECTATION=grant' \
  'P5_EXPECTATION=revoked' \
  'make federation-acceptance-p6' \
  'legacy ambient status: RETIRED' \
  'retain the reproduced secure-revoked five-cluster target'; do
  grep -Fq "${required}" <<<"${lifecycle_plan}" || fail "lifecycle plan omits ${required}"
done

for prohibited in \
  'make acceptance-phase00' \
  'MESH_LOOP_SKIP_HOSTS=1 make demo' \
  'baseline-worktree' \
  'ambientBaselineReproven'; do
  ! grep -Fq "${prohibited}" "${lifecycle}" || \
    fail "target-only lifecycle still contains retired ambient gate ${prohibited}"
  ! grep -Fq "${prohibited}" "${validator}" || \
    fail "target-only validator still contains retired ambient gate ${prohibited}"
done

[[ "$(grep -Fc 'nuke.sh --confirm-exact-federation-target' <<<"${lifecycle_plan}")" == '1' ]] || \
  fail 'lifecycle plan must nuke the prior exact target once before reproduction'
grep -Fq 'old local runtime Git worktree survived the initial exact nuke' "${lifecycle}" || \
  fail 'lifecycle does not prove old runtime Git worktree removal'
grep -Fq 'management bootstrap did not create a fresh local runtime Git worktree' "${lifecycle}" || \
  fail 'lifecycle does not prove clean-room runtime Git bootstrap'
grep -Fq 'P7_LIFECYCLE_HOOK must be an absolute path' "${lifecycle}" || \
  fail 'lifecycle hook path is not guarded'
grep -Fq 'assert_reproduced_target_boundary' "${lifecycle}" || \
  fail 'lifecycle does not retain and validate the reproduced target'
for required in \
  'mesh-loop.federation.p7-clean-room/v2' \
  'targetOnlyCleanRoom:true' \
  'legacyAmbientStatus:"RETIRED"' \
  'legacyAmbientAcceptanceRequired:false' \
  'preUnrelatedClusters' \
  'postUnrelatedClusters' \
  'status:"INCOMPLETE"' \
  'lifecycle.final.tmp' \
  'shasum -a 256' \
  'p5-gitops-sequence.tsv' \
  'p6-effective-state.json' \
  'p6-guided-probes.json' \
  'run-scoped clean-room evidence contains prohibited credential material'; do
  grep -Fq "${required}" "${lifecycle}" || fail "lifecycle evidence manifest omits ${required}"
done
hook_line="$(grep -nF 'run_hook lifecycle-complete p7' "${lifecycle}" | cut -d: -f1)"
finalize_line="$(grep -nF 'mv "${evidence_dir}/lifecycle.final.tmp" "${evidence_dir}/lifecycle.json"' "${lifecycle}" | cut -d: -f1)"
[[ "${hook_line}" =~ ^[0-9]+$ && "${finalize_line}" =~ ^[0-9]+$ && "${hook_line}" -lt "${finalize_line}" ]] || \
  fail 'lifecycle can persist PASS before the completion hook succeeds'
for required in \
  'mesh-loop.federation.validator/v2' \
  'targetOnlyCleanRoom:true' \
  'legacyAmbientStatus:"RETIRED"' \
  'unknownRequiredArtifacts:0' \
  'missingRequiredArtifacts:0' \
  'P5 GitOps evidence is not the exact G0-G4 sequence' \
  'P6 probe evidence has unknown, missing, or incorrect matrix rows' \
  'P6 effective-state probes differ from the retained probe artifact' \
  'merge-base --is-ancestor' \
  'P5 G0-G4 revisions are not five distinct commits' \
  'P6 stage revisions are not distinct' \
  'all(.domains[]; ([.rootFingerprints[]] | sort) == $liveRoots)' \
  '.evidenceRevision == "p6-\(.id)-\(.desiredRevision[0:12])"' \
  'digest differs from the clean-room manifest' \
  'live non-target Kind inventory differs from the clean-room manifest' \
  'live non-target Docker-network inventory differs from the clean-room manifest' \
  'remote discovery credential boundary is unsafe' \
  'tests/federation/bound-public-roots.sh' \
  'tests/federation/exact-authorization.sh' \
  'validator-live-matrix.log' \
  'liveMatrixLogSha256' \
  'rg -q -i' \
  'PASS federation evidence validator'; do
  grep -Fq "${required}" "${validator}" || fail "final evidence validator omits ${required}"
done
if grep -Eq '(^|[[:space:]])eval([[:space:]]|$)' "${lifecycle}"; then
  fail 'lifecycle must not evaluate hook-provided shell text'
fi

printf 'PASS P7 clean-room static: target-only P0-P6 reproduction, exact prior-target nuke, retired ambient non-gate, retained secure-revoked target, preserved non-target inventory, run-scoped sanitized artifacts, deterministic zero-unknown validator, runtime Git clean bootstrap, and hook contract are source-validated\n'
