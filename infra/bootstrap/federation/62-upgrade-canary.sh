#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "${ROOT_DIR}"

mode="${1:-}"
approval="${P7_UPGRADE_APPROVAL:-}"
approval_contract='I-approve-live-p7-mixed-version-canary-20260804'
case "${mode}" in
  preflight) ;;
  rehearse | restore)
    if [[ "${approval}" != "${approval_contract}" ]]; then
      printf 'REFUSED P7 live upgrade: explicit approval token is absent; run preflight or provide the approved change-window token\n' >&2
      exit 65
    fi
    ;;
  -h | --help)
    printf '%s\n' \
      'usage: 62-upgrade-canary.sh preflight|rehearse|restore' \
      '' \
      'preflight  read-only cluster checks plus ignored local evidence snapshot' \
      'rehearse   approval-gated serial b01-a then b02-a mixed-version canary' \
      'restore    approval-gated idempotent restoration to pinned Istio 1.30.3'
    exit 0
    ;;
  *) printf 'REFUSED P7 live upgrade: unknown mode %q\n' "${mode:-empty}" >&2; exit 64 ;;
esac

# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

fail() { printf 'FAIL P7 live upgrade: %s\n' "$*" >&2; exit 1; }

for command_name in curl git helm jq kubectl openssl shasum tar yq; do
  federation_require_cmd "${command_name}"
done

adjacent_version='1.29.6'
pinned_version='1.30.3'
adjacent_revision='p7-1-29-6'
canary_order=(b01-a b02-a)
run_id="${P7_RUN_ID:-}"
rotation_id="${P7_ROTATION_ID:-}"
runtime_revision="${P7_RUNTIME_REVISION:-}"
source_revision="${P7_SOURCE_REVISION:-}"
state_root="$(federation_state_dir)/p7/upgrade"
state_dir="${state_root}/${run_id}"
stage_file="${state_dir}/stage"
baseline_file="${state_dir}/baseline.json"
download_dir="$(federation_state_dir)/downloads"
platform="$(federation_istio_platform)"
adjacent_home="${download_dir}/istio-${adjacent_version}"
pinned_home="${download_dir}/istio-${pinned_version}"
adjacent_archive="${download_dir}/istio-${adjacent_version}-${platform}.tar.gz"
pinned_archive="${download_dir}/istio-${pinned_version}-${platform}.tar.gz"
mutated='false'

[[ "${run_id}" =~ ^[0-9]{8}T[0-9]{6}Z-p7-upgrade-[a-z0-9][a-z0-9-]{1,31}$ ]] || \
  fail 'P7_RUN_ID must match YYYYMMDDTHHMMSSZ-p7-upgrade-<slug>'
[[ "${rotation_id}" =~ ^[a-z0-9][a-z0-9._-]{2,63}$ ]] || fail 'P7_ROTATION_ID is not a bounded immutable ID'
[[ "${runtime_revision}" =~ ^[0-9a-f]{40}$ ]] || fail 'P7_RUNTIME_REVISION is not an immutable Git SHA'
[[ "${source_revision}" =~ ^[0-9a-f]{40}$ ]] || fail 'P7_SOURCE_REVISION is not an immutable Git SHA'

expected_adjacent_sha() {
  case "${platform}" in
    osx-arm64) printf '%s\n' '240329f98b3819ec6840907eeec822f4016c853533de6659c950c167370d162a' ;;
    osx-amd64) printf '%s\n' 'edeef1d18702891c918b8f518777b4ddfe607e1bb25ebf2b73f8cb3bcd8317c1' ;;
    linux-arm64) printf '%s\n' '963d239d1101c08503d351857321eeb1299ab2349dd91fc8db6c8474c7375c56' ;;
    linux-amd64) printf '%s\n' 'dc175d9bc382fa14d7ea1107dc874d256c3f23964c79c257c323a03ad98f3432' ;;
    *) fail "unsupported Istio archive platform ${platform}" ;;
  esac
}

expected_pinned_sha() {
  case "${platform}" in
    osx-arm64) printf '%s\n' '4d78e3effac3253c9348cef73563af405dc3429bea9536eae98a724ee81761c7' ;;
    osx-amd64) printf '%s\n' '9a2b70d8257861156336c89bf33251b90cc77924116c10a281d39d996d4f0bac' ;;
    linux-arm64) printf '%s\n' '926d265818e8ab69de9f81bfe78447c3bc8f4ae32a356a39545b790bfcfd63e5' ;;
    linux-amd64) printf '%s\n' '55ada076ba1b37af49e8a24e5e539b4abccabdb33894c923279edd293eea3993' ;;
    *) fail "unsupported Istio archive platform ${platform}" ;;
  esac
}

write_stage() {
  printf '%s\n' "$1" >"${stage_file}"
  chmod 0600 "${stage_file}"
}

namespace_list() {
  case "$1" in
    b01-a) printf '%s\n' checkout checkout-wrong ;;
    b02-a) printf '%s\n' pricing pricing-negative ;;
    *) fail "unsupported canary cluster $1" ;;
  esac
}

workload_list() {
  case "$1" in
    b01-a)
      printf '%s\n' checkout/checkout checkout/checkout-client \
        checkout/checkout-sibling-client checkout-wrong/checkout-wrong-client
      ;;
    b02-a)
      printf '%s\n' pricing/pricing pricing/pricing-client pricing-negative/pricing-negative
      ;;
    *) fail "unsupported canary cluster $1" ;;
  esac
}

wait_for_exact_ready_pod() {
  local cluster="$1"
  local namespace="$2"
  local selector="$3"
  local pods
  for _ in $(seq 1 150); do
    if pods="$(kubectl --context "kind-${cluster}" -n "${namespace}" get pods -l "${selector}" -o json 2>/dev/null)" &&
      jq -e '.items | length == 1 and .[0].status.phase == "Running" and any(.[0].status.conditions[]?; .type == "Ready" and .status == "True")' \
        <<<"${pods}" >/dev/null; then
      return
    fi
    sleep 2
  done
  fail "${cluster}/${namespace}/${selector} did not converge to exactly one Ready pod"
}

wait_for_workloads() {
  local cluster="$1"
  local item
  local namespace
  local deployment
  for item in $(workload_list "${cluster}"); do
    namespace="${item%/*}"
    deployment="${item#*/}"
    kubectl --context "kind-${cluster}" -n "${namespace}" rollout status \
      "deployment/${deployment}" --timeout=300s >/dev/null
    wait_for_exact_ready_pod "${cluster}" "${namespace}" "app=${deployment}"
  done
  kubectl --context "kind-${cluster}" -n istio-system rollout status \
    deployment/istio-eastwestgateway --timeout=300s >/dev/null
  wait_for_exact_ready_pod "${cluster}" istio-system istio=eastwestgateway
}

restart_workloads() {
  local cluster="$1"
  local item
  local namespace
  local deployment
  for item in $(workload_list "${cluster}"); do
    namespace="${item%/*}"
    deployment="${item#*/}"
    kubectl --context "kind-${cluster}" -n "${namespace}" rollout restart \
      "deployment/${deployment}" >/dev/null
  done
  wait_for_workloads "${cluster}"
}

capture_service() {
  local cluster="$1"
  kubectl --context "kind-${cluster}" -n istio-system get service istio-eastwestgateway -o json | jq -c \
    '{cluster:$cluster,uid:.metadata.uid,clusterIP:.spec.clusterIP,loadBalancerIPs:[.status.loadBalancer.ingress[]?.ip]}' \
    --arg cluster "${cluster}"
}

assert_service_stable() {
  local cluster="$1"
  local expected
  local actual
  expected="$(jq -c --arg cluster "${cluster}" '.gatewayServices[] | select(.cluster == $cluster)' "${baseline_file}")"
  actual="$(capture_service "${cluster}")"
  [[ -n "${expected}" && "${actual}" == "${expected}" ]] || \
    fail "${cluster} east-west gateway Service identity/address drifted"
}

assert_core_invariants() {
  local cluster
  local version
  [[ "$(git rev-parse HEAD)" == "${source_revision}" ]] || fail 'checked-out source revision drifted'
  [[ -z "$(git status --short)" ]] || fail 'source worktree is not clean'
  [[ "$(federation_gitops_current_revision)" == "${runtime_revision}" ]] || fail 'runtime Git revision drifted'
  [[ "$(<"$(federation_state_dir)/pki/rotations/b01/${rotation_id}/stage")" == retired ]] || \
    fail 'B01 root rotation is not retired'
  [[ "$(<"$(federation_state_dir)/p7/rehearsal-ttl/${rotation_id}/status")" == restored ]] || \
    fail 'normal workload certificate TTL is not restored'
  [[ "$(<"$(federation_state_dir)/p7/emergency/${rotation_id}/status")" == recovered ]] || \
    fail 'emergency relationship state is not recovered'
  for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
    federation_target_cluster_owned "${cluster}" || fail "${cluster} is not an exact federation-owned target"
    version="$(kubectl --context "kind-${cluster}" version -o json | jq -r '.serverVersion.gitVersion')"
    [[ "${version}" == "${FEDERATION_KUBERNETES_VERSION}" ]] || fail "${cluster} Kubernetes version is ${version}"
  done
  for cluster in b02-a b02-b; do
    [[ -z "$(kubectl --context "kind-${cluster}" -n pricing get authorizationpolicy \
      pricing-allow-exact-b01-checkout --ignore-not-found -o name)" ]] || \
      fail "${cluster} exact grant is not revoked"
  done
  federation_gitops_assert_revision "${runtime_revision}" || fail 'four Argo Applications are not healthy at the frozen revision'
}

verify_artifact() {
  local archive
  local actual
  local chart
  local expected
  local home
  local label
  local version
  for label in adjacent pinned; do
    if [[ "${label}" == adjacent ]]; then
      archive="${adjacent_archive}"
      expected="$(expected_adjacent_sha)"
      home="${adjacent_home}"
      version="${adjacent_version}"
    else
      archive="${pinned_archive}"
      expected="$(expected_pinned_sha)"
      home="${pinned_home}"
      version="${pinned_version}"
    fi
    [[ -s "${archive}" && ! -L "${archive}" ]] || fail "${label} archive is absent or unsafe: ${archive}"
    actual="$(shasum -a 256 "${archive}" | awk '{print $1}')"
    [[ "${actual}" == "${expected}" ]] || fail "${label} archive SHA-256 mismatch: ${actual}"
    [[ -x "${home}/bin/istioctl" && ! -L "${home}/bin/istioctl" ]] || fail "${label} istioctl is absent or unsafe"
    [[ "$("${home}/bin/istioctl" version --remote=false | awk '/client version:/ {print $3}')" == "${version}" ]] || \
      fail "${label} istioctl version mismatch"
    for chart in \
      "${home}/manifests/charts/gateway/Chart.yaml" \
      "${home}/manifests/charts/istio-control/istio-discovery/Chart.yaml"; do
      [[ -f "${chart}" && ! -L "${chart}" ]] || fail "${label} chart is absent or unsafe: ${chart}"
      [[ "$(yq eval '.version' "${chart}")" == "${version}" && \
        "$(yq eval '.appVersion' "${chart}")" == "${version}" ]] || \
        fail "${label} chart metadata does not match ${version}: ${chart}"
    done
  done
}

run_prechecks() {
  local cluster
  for cluster in "${canary_order[@]}"; do
    "${adjacent_home}/bin/istioctl" --context "kind-${cluster}" x precheck >/dev/null
    "${pinned_home}/bin/istioctl" --context "kind-${cluster}" x precheck --from-version 1.29 >/dev/null
    printf '%s precheck=1.29.6-safe forward-check=1.30.3-safe\n' "${cluster}"
  done
}

capture_baseline() {
  local first
  local second
  mkdir -p "${state_root}" "${state_dir}"
  chmod 0700 "$(federation_state_dir)/p7" "${state_root}" "${state_dir}"
  first="$(capture_service b01-a)"
  second="$(capture_service b02-a)"
  jq -n \
    --arg schema 'mesh-loop.federation.p7-upgrade/v1' \
    --arg runId "${run_id}" --arg sourceRevision "${source_revision}" \
    --arg runtimeRevision "${runtime_revision}" --arg rotationId "${rotation_id}" \
    --arg adjacentVersion "${adjacent_version}" --arg pinnedVersion "${pinned_version}" \
    --arg adjacentArtifactSha256 "$(expected_adjacent_sha)" \
    --arg pinnedArtifactSha256 "$(expected_pinned_sha)" \
    --argjson first "${first}" --argjson second "${second}" \
    '{schemaVersion:$schema,runId:$runId,sourceRevision:$sourceRevision,runtimeRevision:$runtimeRevision,
      rotationId:$rotationId,adjacentVersion:$adjacentVersion,pinnedVersion:$pinnedVersion,
      adjacentArtifactSha256:$adjacentArtifactSha256,pinnedArtifactSha256:$pinnedArtifactSha256,
      gatewayServices:[$first,$second]}' >"${baseline_file}"
  chmod 0600 "${baseline_file}"
  write_stage captured
}

assert_baseline_matches() {
  [[ -s "${baseline_file}" && ! -L "${baseline_file}" ]] || fail 'upgrade baseline evidence is absent'
  [[ "$(jq -r '.sourceRevision' "${baseline_file}")" == "${source_revision}" ]] || fail 'upgrade baseline source SHA drifted'
  [[ "$(jq -r '.runtimeRevision' "${baseline_file}")" == "${runtime_revision}" ]] || fail 'upgrade baseline runtime SHA drifted'
  [[ "$(jq -r '.rotationId' "${baseline_file}")" == "${rotation_id}" ]] || fail 'upgrade baseline rotation ID drifted'
  [[ "$(jq -r '.adjacentArtifactSha256' "${baseline_file}")" == "$(expected_adjacent_sha)" ]] || \
    fail 'upgrade baseline adjacent artifact SHA-256 drifted'
  [[ "$(jq -r '.pinnedArtifactSha256' "${baseline_file}")" == "$(expected_pinned_sha)" ]] || \
    fail 'upgrade baseline pinned artifact SHA-256 drifted'
  assert_service_stable b01-a
  assert_service_stable b02-a
}

run_matrix() {
  local canaries="$1"
  P7_RUN_ID="${run_id}" P7_RUNTIME_REVISION="${runtime_revision}" P7_ROTATION_ID="${rotation_id}" \
  P7_ACTIVE_CANARIES="${canaries}" tests/federation/p7-upgrade-matrix.sh
}

assert_remote_secret_annotations_safe() {
  local destination
  local remote
  local secret
  for pair in "${FEDERATION_IN_DOMAIN_REMOTE_PAIRS[@]}"; do
    destination="${pair%%:*}"
    remote="${pair##*:}"
    secret="$(kubectl --context "kind-${destination}" -n istio-system get \
      "secret/istio-remote-secret-${remote}" -o json)"
    jq -e '.metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"] == null' \
      <<<"${secret}" >/dev/null || \
      fail "${destination} remote discovery credential is copied into a metadata annotation"
  done
}

render_effective_mesh_overlay() {
  local cluster="$1"
  local mesh_file="${state_dir}/${cluster}-effective-mesh.yaml"
  local values_file="${state_dir}/${cluster}-effective-mesh-values.yaml"
  local forbidden_pattern
  kubectl --context "kind-${cluster}" -n istio-system get configmap istio \
    -o jsonpath='{.data.mesh}' >"${mesh_file}"
  yq eval -i ".defaultConfig.discoveryAddress = \"istiod-${adjacent_revision}.istio-system.svc:15012\"" \
    "${mesh_file}"
  yq eval '{"meshConfig": .}' "${mesh_file}" >"${values_file}"
  forbidden_pattern='BEGIN ([A-Z]+ )?PRIVATE'" KEY|client-key-"'data:|client-certificate-'"data:|^[[:space:]]*to"'ken:'
  if rg -n "${forbidden_pattern}" \
    "${mesh_file}" "${values_file}"; then
    fail "${cluster} effective MeshConfig overlay contains private credential material"
  fi
  chmod 0600 "${mesh_file}" "${values_file}"
  printf '%s\n' "${values_file}"
}

stage_peer_mesh_config() {
  local cluster="$1"
  local peer
  local context
  local config_name="istio-${adjacent_revision}"
  local baseline_mesh
  local forbidden_pattern
  peer="$(federation_cluster_peer "${cluster}")"
  context="kind-${peer}"
  [[ -z "$(kubectl --context "${context}" -n istio-system get configmap "${config_name}" \
    --ignore-not-found -o name)" ]] || \
    fail "${peer} already contains ${config_name}; refusing to overwrite unowned peer state"
  baseline_mesh="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  forbidden_pattern='BEGIN ([A-Z]+ )?PRIVATE'" KEY|client-key-"'data:|client-certificate-'"data:|^[[:space:]]*to"'ken:'
  if grep -Eq "${forbidden_pattern}" <<<"${baseline_mesh}"; then
    fail "${peer} baseline MeshConfig contains private credential material"
  fi
  kubectl --context "${context}" -n istio-system get configmap istio -o json | \
    jq --arg name "${config_name}" --arg run "${run_id}" '
      {apiVersion:"v1",kind:"ConfigMap",
       metadata:{name:$name,namespace:"istio-system",
         labels:{"mesh-loop.dev/p7-upgrade-peer-mesh":"true"},
         annotations:{"mesh-loop.dev/p7-upgrade-run":$run}},
       data:{mesh:.data.mesh}}' | \
    kubectl --context "${context}" -n istio-system create -f - >/dev/null
  federation_log "P7 ${peer} staged exact ${config_name} for ${cluster} remote identity discovery"
}

remove_peer_mesh_config() {
  local cluster="$1"
  local peer
  local context
  local config_name="istio-${adjacent_revision}"
  local config
  peer="$(federation_cluster_peer "${cluster}")"
  context="kind-${peer}"
  config="$(kubectl --context "${context}" -n istio-system get configmap "${config_name}" \
    --ignore-not-found -o json)"
  [[ -n "${config}" ]] || return
  [[ "$(jq -r '.metadata.labels["mesh-loop.dev/p7-upgrade-peer-mesh"] // ""' <<<"${config}")" == true && \
    "$(jq -r '.metadata.annotations["mesh-loop.dev/p7-upgrade-run"] // ""' <<<"${config}")" == "${run_id}" ]] || \
    fail "${peer}/${config_name} is not owned by upgrade run ${run_id}; refusing deletion"
  kubectl --context "${context}" -n istio-system delete configmap "${config_name}" --wait=true >/dev/null
  federation_log "P7 ${peer} removed staged ${config_name}"
}

canary_resource_inventory() {
  printf '%s\n' \
    "n|serviceaccount|istiod-${adjacent_revision}" \
    "n|configmap|values-${adjacent_revision}" \
    "n|configmap|istio-${adjacent_revision}" \
    "n|configmap|istio-sidecar-injector-${adjacent_revision}" \
    "n|role.rbac.authorization.k8s.io|istiod-${adjacent_revision}" \
    "n|rolebinding.rbac.authorization.k8s.io|istiod-${adjacent_revision}" \
    "n|service|istiod-${adjacent_revision}" \
    "n|deployment.apps|istiod-${adjacent_revision}" \
    "n|horizontalpodautoscaler.autoscaling|istiod-${adjacent_revision}" \
    "c|clusterrole.rbac.authorization.k8s.io|istiod-clusterrole-${adjacent_revision}-istio-system" \
    "c|clusterrole.rbac.authorization.k8s.io|istiod-gateway-controller-${adjacent_revision}-istio-system" \
    "c|clusterrole.rbac.authorization.k8s.io|istio-reader-clusterrole-${adjacent_revision}-istio-system" \
    "c|clusterrolebinding.rbac.authorization.k8s.io|istiod-clusterrole-${adjacent_revision}-istio-system" \
    "c|clusterrolebinding.rbac.authorization.k8s.io|istiod-gateway-controller-${adjacent_revision}-istio-system" \
    "c|clusterrolebinding.rbac.authorization.k8s.io|istio-reader-clusterrole-${adjacent_revision}-istio-system" \
    "c|mutatingwebhookconfiguration.admissionregistration.k8s.io|istio-sidecar-injector-${adjacent_revision}" \
    "c|validatingwebhookconfiguration.admissionregistration.k8s.io|istio-validator-${adjacent_revision}-istio-system"
}

canary_resources_present() {
  local cluster="$1"
  local kind
  local name
  local scope
  while IFS='|' read -r scope kind name; do
    if [[ "${scope}" == n ]]; then
      [[ -n "$(kubectl --context "kind-${cluster}" -n istio-system get "${kind}" "${name}" --ignore-not-found -o name)" ]] && return 0
    else
      [[ -n "$(kubectl --context "kind-${cluster}" get "${kind}" "${name}" --ignore-not-found -o name)" ]] && return 0
    fi
  done < <(canary_resource_inventory)
  return 1
}

assert_canary_resources_absent() {
  local cluster="$1"
  local kind
  local name
  local residue=()
  local scope
  while IFS='|' read -r scope kind name; do
    if [[ "${scope}" == n ]]; then
      [[ -z "$(kubectl --context "kind-${cluster}" -n istio-system get "${kind}" "${name}" --ignore-not-found -o name)" ]] || \
        residue+=("${kind}/${name}")
    else
      [[ -z "$(kubectl --context "kind-${cluster}" get "${kind}" "${name}" --ignore-not-found -o name)" ]] || \
        residue+=("${kind}/${name}")
    fi
  done < <(canary_resource_inventory)
  [[ "${#residue[@]}" -eq 0 ]] || fail "${cluster} retained adjacent revision resources: ${residue[*]}"
}

install_canary() {
  local cluster="$1"
  local domain
  local context="kind-${cluster}"
  local network
  local domain_values
  local cluster_values
  local mesh_values
  local namespace
  domain="$(federation_cluster_domain "${cluster}")"
  network="$(federation_cluster_mesh_network "${cluster}")"
  domain_values="${ROOT_DIR}/gitops/federation/domains/${domain}/mesh-config/istiod-values.yaml"
  cluster_values="${ROOT_DIR}/gitops/federation/platform/${cluster}/istiod-values.yaml"
  mesh_values="$(render_effective_mesh_overlay "${cluster}")"

  # A revisioned Istiod reads the same revision-named MeshConfig from every
  # remote cluster. Stage only that ConfigMap on the pinned peer so endpoint
  # service accounts retain the exact business-domain trust domain.
  stage_peer_mesh_config "${cluster}"

  helm upgrade --install "istiod-${adjacent_revision}" \
    "${adjacent_home}/manifests/charts/istio-control/istio-discovery" \
    --kube-context "${context}" --namespace istio-system \
    --values "${domain_values}" --values "${cluster_values}" --values "${mesh_values}" \
    --set "revision=${adjacent_revision}" --wait --timeout 5m >/dev/null
  kubectl --context "${context}" -n istio-system rollout status \
    "deployment/istiod-${adjacent_revision}" --timeout=300s >/dev/null

  helm upgrade --install istio-eastwestgateway \
    "${adjacent_home}/manifests/charts/gateway" \
    --kube-context "${context}" --namespace istio-system \
    --set name=istio-eastwestgateway --set "revision=${adjacent_revision}" \
    --set "networkGateway=${network}" --set autoscaling.enabled=false --set replicaCount=1 \
    --wait --timeout 5m >/dev/null
  for namespace in $(namespace_list "${cluster}"); do
    kubectl --context "${context}" label namespace "${namespace}" \
      "istio.io/rev=${adjacent_revision}" istio-injection- --overwrite >/dev/null
  done
  restart_workloads "${cluster}"
  assert_service_stable "${cluster}"
  federation_log "P7 ${cluster} canary is on Istio ${adjacent_version}/${adjacent_revision}"
}

cluster_has_canary_state() {
  local cluster="$1"
  local context="kind-${cluster}"
  local namespace
  if helm status "istiod-${adjacent_revision}" --kube-context "${context}" --namespace istio-system >/dev/null 2>&1; then
    return 0
  fi
  if [[ "$(kubectl --context "${context}" -n istio-system get deployment istio-eastwestgateway \
    -o jsonpath='{.spec.template.metadata.labels.istio\.io/rev}' 2>/dev/null || true)" == "${adjacent_revision}" ]]; then
    return 0
  fi
  for namespace in $(namespace_list "${cluster}"); do
    if [[ "$(kubectl --context "${context}" get namespace "${namespace}" \
      -o jsonpath='{.metadata.labels.istio\.io/rev}' 2>/dev/null || true)" == "${adjacent_revision}" ]]; then
      return 0
    fi
  done
  canary_resources_present "${cluster}" && return 0
  return 1
}

restore_cluster() {
  local cluster="$1"
  local context="kind-${cluster}"
  local network
  local namespace
  network="$(federation_cluster_mesh_network "${cluster}")"
  if ! cluster_has_canary_state "${cluster}"; then
    remove_peer_mesh_config "${cluster}"
    federation_log "P7 ${cluster} already has no adjacent canary state"
    return
  fi

  helm upgrade --install istio-eastwestgateway \
    "${pinned_home}/manifests/charts/gateway" \
    --kube-context "${context}" --namespace istio-system \
    --set name=istio-eastwestgateway --set "networkGateway=${network}" \
    --set autoscaling.enabled=false --set replicaCount=1 \
    --wait --timeout 5m >/dev/null
  for namespace in $(namespace_list "${cluster}"); do
    kubectl --context "${context}" label namespace "${namespace}" \
      istio-injection=enabled istio.io/rev- --overwrite >/dev/null
  done
  restart_workloads "${cluster}"
  if [[ "$(helm list --kube-context "${context}" --namespace istio-system \
    --filter "^istiod-${adjacent_revision}$" -o json | jq 'length')" -eq 1 ]]; then
    helm uninstall "istiod-${adjacent_revision}" --kube-context "${context}" \
      --namespace istio-system --wait --timeout 5m >/dev/null || \
      fail "${cluster} adjacent Istiod Helm uninstall failed"
  fi
  remove_peer_mesh_config "${cluster}"
  assert_canary_resources_absent "${cluster}"
  assert_canary_resources_absent "$(federation_cluster_peer "${cluster}")"
  assert_service_stable "${cluster}"
  federation_log "P7 ${cluster} restored to pinned Istio ${pinned_version}"
}

restore_all() {
  local cluster
  local status=0
  for cluster in "${canary_order[@]}"; do
    if ! (restore_cluster "${cluster}"); then
      status=1
    fi
  done
  return "${status}"
}

rollback_on_error() {
  local status=$?
  local recovery_status=0
  trap - EXIT
  if [[ "${status}" -ne 0 && "${mutated}" == true ]]; then
    printf 'P7 upgrade failure: attempting exact automatic restoration to %s\n' "${pinned_version}" >&2
    set +e
    (restore_all)
    recovery_status=$?
    if [[ "${recovery_status}" -eq 0 ]]; then
      (run_matrix '')
      recovery_status=$?
    fi
    if [[ "${recovery_status}" -eq 0 ]]; then
      write_stage recovered-after-failure
      printf 'P7 upgrade failure: automatic restoration passed the final matrix\n' >&2
    else
      write_stage recovery-required
      printf 'P7 upgrade failure: automatic restoration is incomplete; preserve live state and run restore with the same approval window\n' >&2
    fi
    set -e
  fi
  exit "${status}"
}
trap rollback_on_error EXIT

preflight() {
  infra/bootstrap/federation/61-upgrade.sh validate
  assert_core_invariants
  assert_remote_secret_annotations_safe
  verify_artifact
  run_prechecks
  if [[ -s "${baseline_file}" ]]; then
    assert_baseline_matches
  else
    capture_baseline
  fi
  run_matrix ''
  write_stage prepared
  printf 'PASS P7 upgrade preflight: source=%s runtime=%s rotation=%s artifact=%s; both canaries support 1.29.6 and forward 1.30.3; pristine final matrix passed\n' \
    "${source_revision}" "${runtime_revision}" "${rotation_id}" "$(expected_adjacent_sha)"
}

case "${mode}" in
  preflight)
    preflight
    ;;
  rehearse)
    preflight
    assert_baseline_matches
    write_stage installing-b01-a
    mutated='true'
    install_canary b01-a
    write_stage b01-a-canary
    run_matrix 'b01-a'
    write_stage installing-b02-a
    install_canary b02-a
    write_stage b01-a-b02-a-canary
    run_matrix 'b01-a b02-a'
    write_stage restoring-b01-a
    restore_cluster b01-a
    write_stage b02-a-canary
    run_matrix 'b02-a'
    write_stage restoring-b02-a
    restore_cluster b02-a
    write_stage restored
    run_matrix ''
    mutated='false'
    printf 'PASS P7 live upgrade: serial 1.29.6 canaries b01-a then b02-a, mixed-version matrices, serial forward restoration, no adjacent revision residue, and final all-1.30.3 matrix\n'
    ;;
  restore)
    assert_core_invariants
    verify_artifact
    assert_baseline_matches
    mutated='true'
    restore_all
    write_stage restored
    run_matrix ''
    mutated='false'
    printf 'PASS P7 live upgrade restore: both approved canary clusters are pinned to 1.30.3 with no adjacent revision residue and a passing final matrix\n'
    ;;
esac

trap - EXIT
