#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=../../infra/bootstrap/federation/gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

fail() { printf 'FAIL federation evidence validator: %s\n' "$*" >&2; exit 1; }

[[ "${1:-}" == --live && "$#" -eq 1 ]] || {
  printf 'usage: P7_TARGET_SHA=<40-hex> P7_RUN_ID=<id> tests/federation/validate-evidence.sh --live\n' >&2
  exit 2
}
for command_name in awk cat curl docker git grep helm jq kind kubectl mktemp mv openssl rg rm sed shasum sort tr wc yq; do
  federation_require_cmd "${command_name}"
done

target_sha="${P7_TARGET_SHA:-}"
run_id="${P7_RUN_ID:-}"
evidence_dir="$(federation_state_dir)/evidence/${run_id}"
lifecycle="${evidence_dir}/lifecycle.json"
p5_sequence="${evidence_dir}/p5-gitops-sequence.tsv"
p6_state="${evidence_dir}/p6-effective-state.json"
p6_probes="${evidence_dir}/p6-guided-probes.json"
report="${evidence_dir}/validator.json"
report_pending="${evidence_dir}/validator.pending.json"
report_final_tmp="${evidence_dir}/validator.final.tmp"
live_matrix_log="${evidence_dir}/validator-live-matrix.log"
assertions=0
cluster_records='[]'
root_records='[]'
validator_git_pf_log=''
validator_git_pf_pid=''

cleanup() {
  local status=$?
  set +e
  if [[ -n "${validator_git_pf_pid}" ]]; then
    kill "${validator_git_pf_pid}" >/dev/null 2>&1 || true
    wait "${validator_git_pf_pid}" >/dev/null 2>&1 || true
  fi
  if [[ -n "${validator_git_pf_log}" ]]; then
    case "${validator_git_pf_log}" in
      "${TMPDIR:-/tmp}"/mesh-loop-p7-validator-git.*) rm -f -- "${validator_git_pf_log}" ;;
    esac
  fi
  rm -f -- "${report_pending}" "${report_final_tmp}"
  exit "${status}"
}

pass_assertion() { assertions=$((assertions + 1)); }
require_file() {
  [[ -s "$1" && ! -L "$1" ]] || fail "required evidence file is absent, empty, or a symlink: $1"
  pass_assertion
}

[[ "${target_sha}" =~ ^[0-9a-f]{40}$ ]] || fail 'P7_TARGET_SHA is not a full immutable Git SHA'
[[ "${run_id}" =~ ^[0-9]{8}T[0-9]{6}Z-p7-[a-z0-9-]+$ ]] || fail 'P7_RUN_ID is not an immutable P7 run ID'
trap cleanup EXIT
[[ ! -e "${report}" ]] || fail 'immutable validator report already exists for this run ID'
[[ "$(git rev-parse HEAD)" == "${target_sha}" ]] || fail 'checked-out source does not equal the clean-room target SHA'
pass_assertion
[[ -z "$(git status --porcelain --untracked-files=all)" ]] || fail 'source worktree is not completely clean'
pass_assertion
for file in "${lifecycle}" "${p5_sequence}" "${p6_state}" "${p6_probes}"; do require_file "${file}"; done
jq -e --arg run "${run_id}" --arg target "${target_sha}" '
  .schemaVersion == "mesh-loop.federation.p7-clean-room/v2" and
  .runId == $run and .targetSha == $target and
  .priorTargetNuked == true and .targetOnlyCleanRoom == true and
  .legacyAmbientStatus == "RETIRED" and .legacyAmbientAcceptanceRequired == false and
  .p0ThroughP6Reproduced == true and .terminalAuthorization == "revoked" and
  .targetRetained == true and .status == "PASS" and
  .preUnrelatedClusters == .postUnrelatedClusters and
  .preUnrelatedNetworks == .postUnrelatedNetworks and
  ([.artifacts[].name] | sort) == ["p5-gitops-sequence.tsv","p6-effective-state.json","p6-guided-probes.json"] and
  ([.artifacts[].sha256 | select(test("^[0-9a-f]{64}$"))] | length) == 3 and
  (.bootstrapRuntimeRevision | test("^[0-9a-f]{40}$")) and
  (.runtimeRevision | test("^[0-9a-f]{40}$"))' "${lifecycle}" >/dev/null || \
  fail 'clean-room lifecycle manifest is incomplete or inconsistent'
pass_assertion
for artifact in p5-gitops-sequence.tsv p6-effective-state.json p6-guided-probes.json; do
  recorded_sha="$(jq -r --arg name "${artifact}" '.artifacts[] | select(.name == $name) | .sha256' "${lifecycle}")"
  actual_sha="$(shasum -a 256 "${evidence_dir}/${artifact}" | awk '{print $1}')"
  [[ "${actual_sha}" == "${recorded_sha}" ]] || fail "${artifact} digest differs from the clean-room manifest"
  pass_assertion
done

expected_clusters='b01-a b01-b b02-a b02-b mgmt'
actual_clusters=''
unrelated_clusters=''
while IFS= read -r cluster; do
  [[ -n "${cluster}" ]] || continue
  if federation_is_target_cluster "${cluster}"; then
    actual_clusters="${actual_clusters}${cluster}"$'\n'
  else
    unrelated_clusters="${unrelated_clusters}${cluster}"$'\n'
  fi
done < <(kind get clusters)
actual_clusters="$(printf '%s' "${actual_clusters}" | sed '/^$/d' | sort | tr '\n' ' ' | sed 's/ $//')"
[[ "${actual_clusters}" == "${expected_clusters}" ]] || fail "live target Kind inventory is ${actual_clusters:-empty}"
pass_assertion

unrelated_clusters_json="$(printf '%s' "${unrelated_clusters}" | sed '/^$/d' | sort | jq -Rsc 'split("\n") | map(select(length > 0))')"
jq -e --argjson current "${unrelated_clusters_json}" '.postUnrelatedClusters == $current' "${lifecycle}" >/dev/null || \
  fail 'live non-target Kind inventory differs from the clean-room manifest'
pass_assertion

is_target_network() {
  case "$1" in
    mesh-loop-federation-mgmt | \
    mesh-loop-federation-b01-a | \
    mesh-loop-federation-b01-b | \
    mesh-loop-federation-b02-a | \
    mesh-loop-federation-b02-b | \
    mesh-loop-federation-edge-b02-a | \
    mesh-loop-federation-edge-b02-b) return 0 ;;
    *) return 1 ;;
  esac
}
unrelated_networks=''
while IFS= read -r network; do
  [[ -n "${network}" ]] || continue
  is_target_network "${network}" || unrelated_networks="${unrelated_networks}${network}"$'\n'
done < <(docker network ls --format '{{.Name}}')
unrelated_networks_json="$(printf '%s' "${unrelated_networks}" | sed '/^$/d' | sort | jq -Rsc 'split("\n") | map(select(length > 0))')"
jq -e --argjson current "${unrelated_networks_json}" '.postUnrelatedNetworks == $current' "${lifecycle}" >/dev/null || \
  fail 'live non-target Docker-network inventory differs from the clean-room manifest'
pass_assertion

for network in \
  mesh-loop-federation-mgmt mesh-loop-federation-b01-a mesh-loop-federation-b01-b \
  mesh-loop-federation-b02-a mesh-loop-federation-b02-b \
  mesh-loop-federation-edge-b02-a mesh-loop-federation-edge-b02-b; do
  federation_docker_network_exists "${network}" || fail "required target network ${network} is absent"
  pass_assertion
done

runtime_revision="$(federation_gitops_current_revision)"
[[ "${runtime_revision}" == "$(jq -r '.runtimeRevision' "${lifecycle}")" ]] || \
  fail 'live runtime Git revision differs from the clean-room manifest'
pass_assertion
validator_git_pf_log="$(mktemp "${TMPDIR:-/tmp}/mesh-loop-p7-validator-git.XXXXXX")"
validator_git_pf_pid="$(federation_gitops_start_port_forward "${validator_git_pf_log}")"
federation_gitops_wait_for_gitea || fail 'target runtime Git did not become reachable for evidence validation'
remote_revision_before="$(federation_gitops_remote_revision || true)"
[[ "${remote_revision_before}" == "${runtime_revision}" ]] || \
  fail 'remote runtime Git differs from the clean-room terminal revision before validation'
pass_assertion
bootstrap_runtime_revision="$(jq -r '.bootstrapRuntimeRevision' "${lifecycle}")"
[[ "${bootstrap_runtime_revision}" != "${runtime_revision}" ]] || \
  fail 'clean-room runtime Git did not advance beyond bootstrap'
git -C "$(federation_gitops_worktree)" merge-base --is-ancestor \
  "${bootstrap_runtime_revision}" "${runtime_revision}" || \
  fail 'final runtime Git revision does not descend from bootstrap'
pass_assertion
federation_gitops_assert_revision "${runtime_revision}" || fail 'four Argo Applications are not healthy at the final runtime revision'
pass_assertion

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  context="kind-${cluster}"
  federation_target_cluster_conforms "${cluster}" || fail "${cluster} is not an exact owned target"
  pass_assertion
  kubernetes_version="$(kubectl --context "${context}" version -o json | jq -r '.serverVersion.gitVersion')"
  [[ "${kubernetes_version}" == "${FEDERATION_KUBERNETES_VERSION}" ]] || \
    fail "${cluster} Kubernetes version drifted"
  pass_assertion
  istio_version="$(helm list --kube-context "${context}" -n istio-system --filter '^istiod$' -o json | jq -r '.[0].app_version // ""')"
  [[ "${istio_version}" == "${FEDERATION_ISTIO_VERSION}" ]] || \
    fail "${cluster} Istiod version drifted"
  pass_assertion
  mesh="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  [[ "$(yq eval '.trustDomain' <<<"${mesh}")" == "$(federation_cluster_trust_domain "${cluster}")" ]] || \
    fail "${cluster} effective trust domain drifted"
  ! grep -Fq 'trustDomainAliases:' <<<"${mesh}" || fail "${cluster} contains prohibited trust-domain aliases"
  pass_assertion
  cluster_uid="$(kubectl --context "${context}" get namespace kube-system -o jsonpath='{.metadata.uid}')"
  mesh_id="$(yq eval '.meshId' <<<"${mesh}")"
  [[ -n "${cluster_uid}" && -n "${mesh_id}" ]] || fail "${cluster} cluster UID or mesh ID is absent"
  cluster_records="$(jq -c \
    --arg cluster "${cluster}" --arg uid "${cluster_uid}" \
    --arg kubernetesVersion "${kubernetes_version}" --arg istioVersion "${istio_version}" \
    --arg meshId "${mesh_id}" --arg network "$(federation_cluster_mesh_network "${cluster}")" \
    --arg trustDomain "$(federation_cluster_trust_domain "${cluster}")" \
    '. + [{cluster:$cluster,clusterUid:$uid,kubernetesVersion:$kubernetesVersion,
      istioVersion:$istioVersion,meshId:$meshId,network:$network,trustDomain:$trustDomain}]' \
    <<<"${cluster_records}")"
  pass_assertion
  peer="$(federation_cluster_peer "${cluster}")"
  secret="$(kubectl --context "${context}" -n istio-system get "secret/istio-remote-secret-${peer}" -o json)"
  jq -e --arg peer "istio-remote-secret-${peer}" '
    .metadata.name == $peer and .metadata.labels["istio/multiCluster"] == "true" and
    .metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"] == null' \
    <<<"${secret}" >/dev/null || fail "${cluster} remote discovery credential boundary is unsafe"
  pass_assertion
  [[ -z "$(kubectl --context "${context}" -n istio-system get deployment istiod-p7-1-29-6 --ignore-not-found -o name)" ]] || \
    fail "${cluster} retained adjacent Istiod"
  [[ -z "$(kubectl --context "${context}" -n istio-system get configmap istio-p7-1-29-6 --ignore-not-found -o name)" ]] || \
    fail "${cluster} retained adjacent revision MeshConfig"
  pass_assertion
done

[[ -z "$(kubectl --context kind-mgmt get namespace istio-system --ignore-not-found -o name)" ]] || fail 'mgmt contains Istio'
[[ "$(kubectl --context kind-mgmt get secrets -A -l 'istio/multiCluster=true' -o json | jq '.items | length')" == 0 ]] || \
  fail 'mgmt contains mesh-discovery credentials'
pass_assertion

for domain in b01 b02; do
  root="$(federation_state_dir)/pki/${domain}/root-cert.pem"
  [[ -s "${root}" && ! -L "${root}" ]] || fail "${domain} public root is absent or a symlink"
  root_records="$(jq -c \
    --arg domain "${domain}" \
    --arg fingerprint "$(openssl x509 -in "${root}" -noout -fingerprint -sha256 | sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]')" \
    --arg notBefore "$(openssl x509 -in "${root}" -noout -startdate | sed 's/^[^=]*=//')" \
    --arg notAfter "$(openssl x509 -in "${root}" -noout -enddate | sed 's/^[^=]*=//')" \
    '. + [{domain:$domain,fingerprintSha256:$fingerprint,notBefore:$notBefore,notAfter:$notAfter}]' \
    <<<"${root_records}")"
  pass_assertion
done
[[ "$(jq '[.[].fingerprintSha256] | unique | length' <<<"${root_records}")" == 2 ]] || \
  fail 'B01 and B02 public root fingerprints are not distinct'
pass_assertion

expected_p5=$'G0\tfixtures\nG1\tgrant\nG2\trevoke\nG3\tgrant\nG4\trevoke'
actual_p5="$(awk -F '\t' 'NF == 6 {print $1 "\t" $2}' "${p5_sequence}")"
[[ "${actual_p5}" == "${expected_p5}" ]] || fail 'P5 GitOps evidence is not the exact G0-G4 sequence'
[[ "$(wc -l <"${p5_sequence}" | tr -d ' ')" == 5 ]] || fail 'P5 GitOps evidence contains duplicate or missing rows'
awk -F '\t' 'NF != 6 || $3 !~ /^[0-9a-f]{40}$/ || $4 !~ /^[0-9]+$/ || $5 !~ /^[0-9]+$/ || $6 !~ /^[0-9]+$/ || $5 < $4 {exit 1}' \
  "${p5_sequence}" || fail 'P5 GitOps evidence contains invalid revision or convergence data'
pass_assertion
while IFS=$'\t' read -r _ _ revision _ _ _; do
  git -C "$(federation_gitops_worktree)" cat-file -e "${revision}^{commit}" || \
    fail "P5 evidence revision ${revision} does not exist in runtime Git"
  git -C "$(federation_gitops_worktree)" merge-base --is-ancestor "${revision}" "${runtime_revision}" || \
    fail "P5 evidence revision ${revision} is not an ancestor of final runtime Git"
done <"${p5_sequence}"
p5_revisions=()
while IFS= read -r revision; do p5_revisions+=("${revision}"); done < <(awk -F '\t' '{print $3}' "${p5_sequence}")
[[ "${#p5_revisions[@]}" -eq 5 && \
  "$(printf '%s\n' "${p5_revisions[@]}" | sort -u | wc -l | tr -d ' ')" == 5 ]] || \
  fail 'P5 G0-G4 revisions are not five distinct commits'
for index in 0 1 2 3; do
  git -C "$(federation_gitops_worktree)" merge-base --is-ancestor \
    "${p5_revisions[${index}]}" "${p5_revisions[$((index + 1))]}" || \
    fail 'P5 G0-G4 revisions are not in strict forward ancestry order'
done
pass_assertion

live_root_fingerprints="$(jq '[.[].fingerprintSha256] | sort' <<<"${root_records}")"
jq -e --arg revision "${runtime_revision}" --argjson liveRoots "${live_root_fingerprints}" '
  .schemaVersion == "mesh-loop.federation.evidence/v1" and
  .desiredRevision == $revision and
  .evidenceRevision == "p6-revoked-\($revision[0:12])" and
  ([.domains[].domainId] | sort) == ["b01","b02"] and
  all(.domains[]; ([.rootFingerprints[]] | sort) == $liveRoots) and
  ([.trustRelationships[].id] | sort) == ["b01-trusts-b02","b02-trusts-b01"] and
  ([.trustRelationships[] | select(.bound == true)] | length) == 2 and
  all(.trustRelationships[]; ([.validatorRootFingerprints[]] | sort) == $liveRoots) and
  .grants == [{"id":"b01-checkout-to-b02-pricing","enforced":false,
    "observedPrincipal":"spiffe://b01.mesh.local/ns/checkout/sa/checkout"}] and
  (.probes | length) == 20' "${p6_state}" >/dev/null || fail 'final P6 effective-state evidence is not secure revoked'
pass_assertion
jq -s -e '.[0].probes == .[1]' "${p6_state}" "${p6_probes}" >/dev/null || \
  fail 'P6 effective-state probes differ from the retained probe artifact'
pass_assertion
jq -e '
  def expected_ids:
    [(["trustless","trust-only","exact-grant","sibling-denied","revoked"][]) as $stage |
     (["b01-a","b01-b"][]) as $source | (["b02-a","b02-b"][]) as $destination |
     "\($stage)-\($source)-\($destination)"];
  length == 20 and ([.[].id] | unique | length) == 20 and
  ([.[].id] | sort) == (expected_ids | sort) and
  ([(["trustless","trust-only","exact-grant","sibling-denied","revoked"][]) as $stage |
     [.[] | select(.id | startswith("\($stage)-")) | .desiredRevision] | unique | length] |
    all(. == 1)) and
  all(.[];
    (.sourceCluster == "b01-a" or .sourceCluster == "b01-b") and
    (.destinationCluster == "b02-a" or .destinationCluster == "b02-b") and
    (.desiredRevision | test("^[0-9a-f]{40}$")) and
    .evidenceRevision == "p6-\(.id)-\(.desiredRevision[0:12])" and
    if (.id | startswith("trustless-")) then
      .id == "trustless-\(.sourceCluster)-\(.destinationCluster)" and
      .result == "FAILED" and .httpStatus == 503 and .observedPrincipal == null and .destinationMarker == null
    elif (.id | startswith("trust-only-")) then
      .id == "trust-only-\(.sourceCluster)-\(.destinationCluster)" and
      .result == "DENIED" and .httpStatus == 403 and
      .observedPrincipal == "spiffe://b01.mesh.local/ns/checkout/sa/checkout" and .destinationMarker == null
    elif (.id | startswith("exact-grant-")) then
      .id == "exact-grant-\(.sourceCluster)-\(.destinationCluster)" and
      .result == "ALLOWED" and .httpStatus == 200 and
      .observedPrincipal == "spiffe://b01.mesh.local/ns/checkout/sa/checkout" and
      .destinationMarker == .destinationCluster
    elif (.id | startswith("sibling-denied-")) then
      .id == "sibling-denied-\(.sourceCluster)-\(.destinationCluster)" and
      .result == "DENIED" and .httpStatus == 403 and
      .observedPrincipal == "spiffe://b01.mesh.local/ns/checkout/sa/checkout-sibling" and .destinationMarker == null
    else
      .id == "revoked-\(.sourceCluster)-\(.destinationCluster)" and
      .result == "DENIED" and .httpStatus == 403 and
      .observedPrincipal == "spiffe://b01.mesh.local/ns/checkout/sa/checkout" and .destinationMarker == null
    end)' \
  "${p6_probes}" >/dev/null || fail 'P6 probe evidence has unknown, missing, or incorrect matrix rows'
pass_assertion
while IFS= read -r revision; do
  git -C "$(federation_gitops_worktree)" cat-file -e "${revision}^{commit}" || \
    fail "P6 evidence revision ${revision} does not exist in runtime Git"
  git -C "$(federation_gitops_worktree)" merge-base --is-ancestor "${revision}" "${runtime_revision}" || \
    fail "P6 evidence revision ${revision} is not an ancestor of final runtime Git"
done < <(jq -r '.[].desiredRevision' "${p6_probes}" | sort -u)
stage_revision() {
  jq -r --arg prefix "$1" '[.[] | select(.id | startswith($prefix + "-")) | .desiredRevision] | unique | .[0]' \
    "${p6_probes}"
}
trustless_revision="$(stage_revision trustless)"
trust_only_revision="$(stage_revision trust-only)"
exact_grant_revision="$(stage_revision exact-grant)"
sibling_denied_revision="$(stage_revision sibling-denied)"
revoked_revision="$(stage_revision revoked)"
[[ "${exact_grant_revision}" == "${sibling_denied_revision}" && \
  "$(printf '%s\n' "${trustless_revision}" "${trust_only_revision}" "${exact_grant_revision}" "${revoked_revision}" | sort -u | wc -l | tr -d ' ')" == 4 ]] || \
  fail 'P6 stage revisions are not distinct, with sibling denial bound to exact-grant revision'
git -C "$(federation_gitops_worktree)" merge-base --is-ancestor "${trustless_revision}" "${trust_only_revision}" || \
  fail 'P6 trustless revision is not an ancestor of trust-only'
git -C "$(federation_gitops_worktree)" merge-base --is-ancestor "${trust_only_revision}" "${exact_grant_revision}" || \
  fail 'P6 trust-only revision is not an ancestor of exact-grant'
git -C "$(federation_gitops_worktree)" merge-base --is-ancestor "${exact_grant_revision}" "${revoked_revision}" || \
  fail 'P6 exact-grant revision is not an ancestor of revoked'
pass_assertion

if rg -q -i 'BEGIN ([A-Z]+ )?PRIVATE KEY|client[-_]?key[-_]?data|client[-_]?certificate[-_]?data|["[:space:]]token["[:space:]]*:|bearer[-_]?token|["[:space:]]password["[:space:]]*:|session[-_]?cookie' \
  "${evidence_dir}"; then
  fail 'run-scoped evidence contains prohibited credential material'
fi
pass_assertion

set +e
(
  set -e
  tests/federation/bound-public-roots.sh
  env P5_EXPECTATION=revoked P5_EVIDENCE_PHASE=P7-final-evidence tests/federation/exact-authorization.sh
) >"${live_matrix_log}" 2>&1
live_matrix_status=$?
set -e
chmod 0600 "${live_matrix_log}"
if rg -q -i 'BEGIN ([A-Z]+ )?PRIVATE KEY|client[-_]?key[-_]?data|client[-_]?certificate[-_]?data|["[:space:]]token["[:space:]]*:|bearer[-_]?token|["[:space:]]password["[:space:]]*:|session[-_]?cookie' \
  "${evidence_dir}"; then
  fail 'live matrix evidence contains prohibited credential material'
fi
if [[ "${live_matrix_status}" -ne 0 ]]; then
  cat "${live_matrix_log}"
  fail "live bound-root/revoked matrices exited ${live_matrix_status}"
fi
cat "${live_matrix_log}"
pass_assertion
pass_assertion

report_assertion_count=$((assertions + 3))
jq -n --arg schemaVersion 'mesh-loop.federation.validator/v2' \
  --arg runId "${run_id}" --arg targetSha "${target_sha}" \
  --arg bootstrapRuntimeRevision "${bootstrap_runtime_revision}" \
  --arg runtimeRevision "${runtime_revision}" \
  --arg remoteRevisionBefore "${remote_revision_before}" \
  --arg remoteRevisionAfter "${runtime_revision}" \
  --arg liveMatrixLogSha256 "$(shasum -a 256 "${live_matrix_log}" | awk '{print $1}')" \
  --argjson assertionCount "${report_assertion_count}" --argjson clusters "${cluster_records}" \
  --argjson publicRoots "${root_records}" \
  '{schemaVersion:$schemaVersion,runId:$runId,targetSha:$targetSha,
    bootstrapRuntimeRevision:$bootstrapRuntimeRevision,
    runtimeRevision:$runtimeRevision,targetOnlyCleanRoom:true,
    remoteRevisionBefore:$remoteRevisionBefore,remoteRevisionAfter:$remoteRevisionAfter,
    legacyAmbientStatus:"RETIRED",
    clusters:$clusters,publicRoots:$publicRoots,
    liveMatrixLogSha256:$liveMatrixLogSha256,
    assertionCount:$assertionCount,unknownRequiredArtifacts:0,
    missingRequiredArtifacts:0,result:"INCOMPLETE"}' >"${report_pending}"
chmod 0600 "${report_pending}"
jq '.result = "PASS"' "${report_pending}" >"${report_final_tmp}"
chmod 0600 "${report_final_tmp}"

remote_revision_before_argo="$(federation_gitops_remote_revision || true)"
[[ "${remote_revision_before_argo}" == "${runtime_revision}" && \
  "$(federation_gitops_current_revision)" == "${runtime_revision}" ]] || \
  fail 'remote or local runtime Git changed during evidence validation'
pass_assertion
federation_gitops_assert_revision "${runtime_revision}" || \
  fail 'four Argo Applications changed during evidence validation'
pass_assertion
remote_revision_after_argo="$(federation_gitops_remote_revision || true)"
[[ "${remote_revision_after_argo}" == "${runtime_revision}" && \
  "$(federation_gitops_current_revision)" == "${runtime_revision}" ]] || \
  fail 'remote or local runtime Git changed after final Argo validation'
pass_assertion
[[ "${assertions}" == "${report_assertion_count}" ]] || fail 'validator assertion count drifted during finalization'
mv "${report_final_tmp}" "${report}"
rm -f -- "${report_pending}"
printf 'PASS federation evidence validator: run=%s target=%s runtime=%s assertions=%s unknown=0 missing=0\n' \
  "${run_id}" "${target_sha}" "${runtime_revision}" "${assertions}"
