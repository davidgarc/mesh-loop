#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=../../infra/bootstrap/federation/gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

fail() { printf 'FAIL P7 upgrade matrix: %s\n' "$*" >&2; exit 1; }

for command_name in helm jq kubectl openssl yq; do
  federation_require_cmd "${command_name}"
done

runtime_revision="${P7_RUNTIME_REVISION:-}"
rotation_id="${P7_ROTATION_ID:-}"
run_id="${P7_RUN_ID:-}"
active_canaries=" ${P7_ACTIVE_CANARIES:-} "
adjacent_revision='p7-1-29-6'
adjacent_version='1.29.6'
pinned_version='1.30.3'
download_dir="$(federation_state_dir)/downloads"
pinned_istioctl="${download_dir}/istio-${pinned_version}/bin/istioctl"
old_root="$(federation_state_dir)/pki/b01/root-cert.pem"
new_root="$(federation_state_dir)/pki/rotations/b01/${rotation_id}/root-cert.pem"

[[ "${runtime_revision}" =~ ^[0-9a-f]{40}$ ]] || fail 'P7_RUNTIME_REVISION is not an immutable Git SHA'
[[ "${rotation_id}" =~ ^[a-z0-9][a-z0-9._-]{2,63}$ ]] || fail 'P7_ROTATION_ID is not a bounded immutable ID'
[[ "${run_id}" =~ ^[0-9]{8}T[0-9]{6}Z-p7-upgrade-[a-z0-9][a-z0-9-]{1,31}$ ]] || \
  fail 'P7_RUN_ID is not a bounded immutable upgrade run ID'
[[ -x "${pinned_istioctl}" ]] || fail 'pinned upgrade istioctl distribution is absent'
[[ "$(federation_gitops_current_revision)" == "${runtime_revision}" ]] || fail 'runtime Git drifted before upgrade matrix'
[[ -f "${old_root}" && -f "${new_root}" ]] || fail 'rotation public-root evidence is absent'

for candidate in ${P7_ACTIVE_CANARIES:-}; do
  case "${candidate}" in b01-a | b02-a) ;; *) fail "unsupported active canary ${candidate}" ;; esac
done
[[ "${active_canaries}" != *' b02-a b01-a '* ]] || fail 'active canaries are not in the exact serial order'

is_canary() {
  [[ "${active_canaries}" == *" $1 "* ]]
}

is_canary_peer() {
  case "$1" in
    b01-b) is_canary b01-a ;;
    b02-b) is_canary b02-a ;;
    *) return 1 ;;
  esac
}

helm_app_version() {
  local context="$1"
  local release="$2"
  helm list --kube-context "${context}" --namespace istio-system --filter "^${release}$" -o json | \
    jq -r 'if length == 1 and .[0].status == "deployed" then .[0].app_version else "" end'
}

proxy_record() {
  local context="$1"
  local namespace="$2"
  local selector="$3"
  kubectl --context "${context}" -n "${namespace}" get pods -l "${selector}" -o json | jq -c '
    [.items[] | select(.status.phase == "Running") |
      select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))] as $ready |
    if ($ready | length) != 1 then empty else
      $ready[0] as $pod |
      [((($pod.spec.containers // []) + ($pod.spec.initContainers // []))[]) |
        select(.name == "istio-proxy") |
        {pod:$pod.metadata.name,image:.image,revision:($pod.metadata.annotations["istio.io/rev"] // ""),
         xdsAgent:([.env[]? | select(.name == "PROXY_CONFIG_XDS_AGENT") | .value][0] // "")}][0]
    end'
}

assert_proxy() {
  local cluster="$1"
  local namespace="$2"
  local selector="$3"
  local expected_version="$4"
  local expected_revision="$5"
  local record
  record="$(proxy_record "kind-${cluster}" "${namespace}" "${selector}")"
  [[ -n "${record}" ]] || fail "${cluster}/${namespace}/${selector} is not exactly one Ready injected pod"
  [[ "$(jq -r '.image' <<<"${record}")" == *":${expected_version}"* ]] || \
    fail "${cluster}/${namespace}/${selector} proxy is not ${expected_version}: $(jq -r '.image' <<<"${record}")"
  [[ "$(jq -r '.revision' <<<"${record}")" == "${expected_revision}" ]] || \
    fail "${cluster}/${namespace}/${selector} injection revision is not ${expected_revision}"
  [[ "$(jq -r '.xdsAgent' <<<"${record}")" == true ]] || \
    fail "${cluster}/${namespace}/${selector} lost PROXY_CONFIG_XDS_AGENT=true"
}

normalize_mesh() {
  yq eval '.defaultConfig.discoveryAddress = "__REVISION_CONTROL_PLANE__"' | yq eval -o=json '.' | jq -cS .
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

assert_canary_resources_absent() {
  local cluster="$1"
  local allow_peer_mesh="${2:-false}"
  local kind
  local name
  local residue=()
  local scope
  while IFS='|' read -r scope kind name; do
    if [[ "${allow_peer_mesh}" == true && "${scope}|${kind}|${name}" == \
      "n|configmap|istio-${adjacent_revision}" ]]; then
      continue
    fi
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

assert_peer_mesh_config() {
  local cluster="$1"
  local context="kind-${cluster}"
  local config
  local baseline_mesh
  local staged_mesh
  local expected_trust_domain
  config="$(kubectl --context "${context}" -n istio-system get \
    "configmap/istio-${adjacent_revision}" -o json)"
  [[ "$(jq -r '.metadata.labels["mesh-loop.dev/p7-upgrade-peer-mesh"] // ""' <<<"${config}")" == true ]] || \
    fail "${cluster} revision peer MeshConfig lacks its exact ownership label"
  [[ "$(jq -r '.metadata.annotations["mesh-loop.dev/p7-upgrade-run"] // ""' <<<"${config}")" == "${run_id}" ]] || \
    fail "${cluster} revision peer MeshConfig is not owned by ${run_id}"
  baseline_mesh="$(kubectl --context "${context}" -n istio-system get configmap istio \
    -o jsonpath='{.data.mesh}' | yq eval -o=json '.' | jq -cS .)"
  staged_mesh="$(jq -r '.data.mesh' <<<"${config}" | yq eval -o=json '.' | jq -cS .)"
  [[ "${staged_mesh}" == "${baseline_mesh}" ]] || \
    fail "${cluster} revision peer MeshConfig differs from its pinned baseline"
  expected_trust_domain="$(federation_cluster_trust_domain "${cluster}")"
  [[ "$(jq -r '.trustDomain // ""' <<<"${staged_mesh}")" == "${expected_trust_domain}" ]] || \
    fail "${cluster} revision peer MeshConfig lost ${expected_trust_domain}"
  [[ "$(jq -r 'has("trustDomainAliases")' <<<"${staged_mesh}")" == false ]] || \
    fail "${cluster} revision peer MeshConfig contains prohibited trust-domain aliases"
  printf '%s revision-peer-mesh=%s trust-domain=%s\n' \
    "${cluster}" "${adjacent_revision}" "${expected_trust_domain}"
}

proxy_targets() {
  case "$1" in
    b01-a | b01-b)
      printf '%s\n' \
        'istio-system|istio=eastwestgateway' \
        'checkout|app=checkout' \
        'checkout|app=checkout-client' \
        'checkout|app=checkout-sibling-client' \
        'checkout-wrong|app=checkout-wrong-client'
      ;;
    b02-a | b02-b)
      printf '%s\n' \
        'istio-system|istio=eastwestgateway' \
        'pricing|app=pricing' \
        'pricing|app=pricing-client' \
        'pricing-negative|app=pricing-negative'
      ;;
    *) fail "unsupported proxy target cluster $1" ;;
  esac
}

assert_xds_association() {
  local cluster="$1"
  local expected_version="$2"
  local expected_revision="$3"
  local expected_ids=()
  local matched
  local namespace
  local pod
  local selector
  local status
  local target_count=0
  while IFS='|' read -r namespace selector; do
    pod="$(kubectl --context "kind-${cluster}" -n "${namespace}" get pod -l "${selector}" \
      -o jsonpath='{.items[0].metadata.name}')"
    [[ -n "${pod}" ]] || fail "${cluster}/${namespace}/${selector} lacks an xDS target pod"
    expected_ids+=("${pod}.${namespace}")
    target_count=$((target_count + 1))
  done < <(proxy_targets "${cluster}")

  for _ in $(seq 1 60); do
    # Istio 1.29.6 ignores proxy-status -o json. The verified 1.30.3 client is
    # backward-compatible with the adjacent revision and supplies structured
    # control-plane/proxy association evidence for both versions.
    if status="$("${pinned_istioctl}" --context "kind-${cluster}" proxy-status \
      --revision "${expected_revision}" -o json 2>/dev/null)" &&
      jq -e --arg version "${expected_version}" \
        '(.controlPlane.identifier | fromjson | .Info.version) == $version' <<<"${status}" >/dev/null &&
      jq -e '[.resources[].genericXdsConfigs[]? | select(.configStatus != "SYNCED")] | length == 0' \
        <<<"${status}" >/dev/null &&
      [[ "$(jq '.resources | length' <<<"${status}")" -eq "${target_count}" ]]; then
      matched=true
      for pod in "${expected_ids[@]}"; do
        if ! jq -e --arg id "${pod}" --arg version "${expected_version}" \
          'any(.resources[]; .node.id == $id and .node.metadata.ISTIO_VERSION == $version)' \
          <<<"${status}" >/dev/null; then
          matched=false
          break
        fi
      done
      if [[ "${matched}" == true ]]; then
        printf '%s xds-control-plane=%s revision=%s proxies=%s\n' \
          "${cluster}" "${expected_version}" "${expected_revision}" "${target_count}"
        return
      fi
    fi
    sleep 2
  done
  fail "${cluster} proxies did not converge exclusively to ${expected_version}/${expected_revision} Istiod"
}

assert_control_plane() {
  local cluster="$1"
  local context="kind-${cluster}"
  local baseline
  local canary
  local baseline_mesh
  local canary_mesh
  baseline="$(kubectl --context "${context}" -n istio-system get deployment istiod -o json)"
  [[ "$(jq -r '[.spec.template.spec.containers[] | select(.name == "discovery") | .image][0] // ""' <<<"${baseline}")" == *":${pinned_version}" ]] || \
    fail "${cluster} baseline Istiod is not ${pinned_version}"
  [[ "$(jq -r '[.spec.template.spec.containers[] | select(.name == "discovery") | .env[]? | select(.name == "ISTIO_MULTIROOT_MESH") | .value][0] // ""' <<<"${baseline}")" == true ]] || \
    fail "${cluster} baseline Istiod lost ISTIO_MULTIROOT_MESH=true"
  [[ "$(helm_app_version "${context}" istiod)" == "${pinned_version}" ]] || fail "${cluster} baseline Istiod Helm release drifted"

  if is_canary "${cluster}"; then
    [[ "$(helm_app_version "${context}" "istiod-${adjacent_revision}")" == "${adjacent_version}" ]] || \
      fail "${cluster} adjacent Istiod Helm release is not ${adjacent_version}"
    canary="$(kubectl --context "${context}" -n istio-system get deployment "istiod-${adjacent_revision}" -o json)"
    [[ "$(jq -r '[.spec.template.spec.containers[] | select(.name == "discovery") | .image][0] // ""' <<<"${canary}")" == *":${adjacent_version}" ]] || \
      fail "${cluster} adjacent Istiod image is not ${adjacent_version}"
    [[ "$(jq -r '[.spec.template.spec.containers[] | select(.name == "discovery") | .env[]? | select(.name == "ISTIO_MULTIROOT_MESH") | .value][0] // ""' <<<"${canary}")" == true ]] || \
      fail "${cluster} adjacent Istiod lost ISTIO_MULTIROOT_MESH=true"
    [[ "$(kubectl --context "${context}" -n istio-system get configmap "istio-${adjacent_revision}" \
      -o jsonpath='{.data.mesh}' | yq eval '.defaultConfig.discoveryAddress')" == \
      "istiod-${adjacent_revision}.istio-system.svc:15012" ]] || \
      fail "${cluster} adjacent MeshConfig does not target revisioned Istiod"
    baseline_mesh="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}' | normalize_mesh)"
    canary_mesh="$(kubectl --context "${context}" -n istio-system get configmap "istio-${adjacent_revision}" -o jsonpath='{.data.mesh}' | normalize_mesh)"
    [[ "${canary_mesh}" == "${baseline_mesh}" ]] || \
      fail "${cluster} adjacent MeshConfig differs from the accepted baseline beyond its revision-specific discoveryAddress"
  else
    [[ -z "$(helm_app_version "${context}" "istiod-${adjacent_revision}")" ]] || fail "${cluster} retained the adjacent Istiod Helm release"
    [[ -z "$(kubectl --context "${context}" -n istio-system get deployment "istiod-${adjacent_revision}" --ignore-not-found -o name)" ]] || \
      fail "${cluster} retained the adjacent Istiod deployment"
    if is_canary_peer "${cluster}"; then
      assert_canary_resources_absent "${cluster}" true
      assert_peer_mesh_config "${cluster}"
    else
      assert_canary_resources_absent "${cluster}"
    fi
  fi
}

assert_remote_endpoint_identity() {
  local cluster="$1"
  local peer
  local namespace
  local app
  local host
  local shard
  local expected_service_account
  local endpointz
  peer="$(federation_cluster_peer "${cluster}")"
  namespace="$(federation_cluster_app_namespace "${cluster}")"
  app="$(federation_cluster_app_name "${cluster}")"
  host="${app}-${peer}.${namespace}.svc.cluster.local"
  shard="Kubernetes/${peer}"
  expected_service_account="spiffe://$(federation_cluster_trust_domain "${cluster}")/ns/${namespace}/sa/${app}"
  for _ in $(seq 1 60); do
    if endpointz="$("${pinned_istioctl}" --context "kind-${cluster}" x internal-debug endpointz \
      --revision "${adjacent_revision}" 2>/dev/null)" &&
      jq -e --arg host "${host}" --arg shard "${shard}" --arg sa "${expected_service_account}" '
        [.[$host][]?.Shards[$shard][]?.ServiceAccount] as $accounts |
        ($accounts | length) > 0 and all($accounts[]; . == $sa)' <<<"${endpointz}" >/dev/null; then
      printf '%s remote-endpoint=%s shard=%s service-account=%s\n' \
        "${cluster}" "${host}" "${shard}" "${expected_service_account}"
      return
    fi
    sleep 2
  done
  fail "${cluster} adjacent Istiod did not discover ${peer} with exact service account ${expected_service_account}"
}

assert_namespace_revision() {
  local cluster="$1"
  local namespace="$2"
  local labels
  labels="$(kubectl --context "kind-${cluster}" get namespace "${namespace}" -o json)"
  if is_canary "${cluster}"; then
    [[ "$(jq -r '.metadata.labels["istio.io/rev"] // ""' <<<"${labels}")" == "${adjacent_revision}" ]] || \
      fail "${cluster}/${namespace} does not select ${adjacent_revision}"
    [[ -z "$(jq -r '.metadata.labels["istio-injection"] // ""' <<<"${labels}")" ]] || \
      fail "${cluster}/${namespace} retained the legacy injection selector"
  else
    [[ "$(jq -r '.metadata.labels["istio-injection"] // ""' <<<"${labels}")" == enabled ]] || \
      fail "${cluster}/${namespace} did not return to default injection"
    [[ -z "$(jq -r '.metadata.labels["istio.io/rev"] // ""' <<<"${labels}")" ]] || \
      fail "${cluster}/${namespace} retained a revision selector"
  fi
}

assert_cluster_versions() {
  local cluster="$1"
  local expected_version="${pinned_version}"
  local expected_revision='default'
  local gateway
  local namespace
  if is_canary "${cluster}"; then
    expected_version="${adjacent_version}"
    expected_revision="${adjacent_revision}"
  fi
  assert_control_plane "${cluster}"
  [[ "$(helm_app_version "kind-${cluster}" istio-eastwestgateway)" == "${expected_version}" ]] || \
    fail "${cluster} gateway Helm release is not ${expected_version}"
  gateway="$(kubectl --context "kind-${cluster}" -n istio-system get deployment istio-eastwestgateway -o json)"
  if is_canary "${cluster}"; then
    [[ "$(jq -r '.spec.template.metadata.labels["istio.io/rev"] // ""' <<<"${gateway}")" == "${adjacent_revision}" ]] || \
      fail "${cluster} gateway does not select the adjacent revision"
  else
    [[ -z "$(jq -r '.spec.template.metadata.labels["istio.io/rev"] // ""' <<<"${gateway}")" ]] || \
      fail "${cluster} gateway retained a revision selector"
  fi
  assert_proxy "${cluster}" istio-system istio=eastwestgateway "${expected_version}" "${expected_revision}"

  case "${cluster}" in
    b01-a | b01-b)
      for namespace in checkout checkout-wrong; do assert_namespace_revision "${cluster}" "${namespace}"; done
      assert_proxy "${cluster}" checkout app=checkout "${expected_version}" "${expected_revision}"
      assert_proxy "${cluster}" checkout app=checkout-client "${expected_version}" "${expected_revision}"
      assert_proxy "${cluster}" checkout app=checkout-sibling-client "${expected_version}" "${expected_revision}"
      assert_proxy "${cluster}" checkout-wrong app=checkout-wrong-client "${expected_version}" "${expected_revision}"
      ;;
    b02-a | b02-b)
      for namespace in pricing pricing-negative; do assert_namespace_revision "${cluster}" "${namespace}"; done
      assert_proxy "${cluster}" pricing app=pricing "${expected_version}" "${expected_revision}"
      assert_proxy "${cluster}" pricing app=pricing-client "${expected_version}" "${expected_revision}"
      assert_proxy "${cluster}" pricing-negative app=pricing-negative "${expected_version}" "${expected_revision}"
      ;;
  esac
  assert_xds_association "${cluster}" "${expected_version}" "${expected_revision}"
  if is_canary "${cluster}"; then
    assert_remote_endpoint_identity "${cluster}"
  fi
  printf '%s active-proxy-version=%s revision=%s\n' "${cluster}" "${expected_version}" "${expected_revision}"
}

call_in_domain() {
  local source="$1"
  local destination="$2"
  local app
  local namespace
  local pod
  local response
  local status
  local probe
  local expected_peer
  local ready='false'
  namespace="$(federation_cluster_app_namespace "${source}")"
  app="$(federation_cluster_app_name "${source}")"
  pod="$(kubectl --context "kind-${source}" -n "${namespace}" get pod -l "app=${app}-client" -o jsonpath='{.items[0].metadata.name}')"
  probe="p7-upgrade-${source}-${destination}-$$-$(date +%s)"
  for _ in $(seq 1 90); do
    if [[ "${source}" == b01-* ]]; then
      if response="$(kubectl --context "kind-${source}" -n "${namespace}" exec "${pod}" -c curl -- \
        curl --fail --silent --show-error --max-time 10 -H 'Connection: close' \
          -H "X-Mesh-Loop-Probe-ID: ${probe}" \
          "http://${app}-${destination}.${namespace}.svc.cluster.local/" 2>/dev/null)"; then
        ready='true'
        break
      fi
    else
      response="$(kubectl --context "kind-${source}" -n "${namespace}" exec "${pod}" -c curl -- \
        curl --silent --show-error --max-time 10 -H 'Connection: close' \
          -H "X-Mesh-Loop-Probe-ID: ${probe}" --write-out $'\n%{http_code}' \
          "http://${app}-${destination}.${namespace}.svc.cluster.local/" 2>/dev/null || true)"
      status="${response##*$'\n'}"
      if [[ "${status}" == 403 ]]; then
        ready='true'
        break
      fi
    fi
    sleep 2
  done
  [[ "${ready}" == true ]] || fail "${source}->${destination} in-domain route did not converge"
  if [[ "${source}" == b01-* ]]; then
    [[ "${response}" == *"\"cluster\":\"${destination}\""* ]] || fail "${source}->${destination} returned an ambiguous endpoint: ${response}"
    printf '%s -> %s in-domain marker=%s\n' "${source}" "${destination}" "${destination}"
    return
  fi

  expected_peer='spiffe://b02.mesh.local/ns/pricing/sa/pricing'
  for _ in $(seq 1 30); do
    if kubectl --context "kind-${destination}" -n pricing logs -l app=pricing -c istio-proxy \
      --since=5m --prefix 2>/dev/null | grep -F "probe=${probe}" | grep -Fq "downstream_peer=${expected_peer}"; then
      printf '%s -> %s in-domain HTTP=403 peer=%s default-deny=effective\n' \
        "${source}" "${destination}" "${expected_peer}"
      return
    fi
    sleep 1
  done
  fail "${source}->${destination} lacks probe-bound B02 destination-sidecar route evidence"
}

tests/federation/management-gitops.sh
for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do assert_cluster_versions "${cluster}"; done
for domain in b01 b02; do
  call_in_domain "${domain}-a" "${domain}-a"
  call_in_domain "${domain}-a" "${domain}-b"
  call_in_domain "${domain}-b" "${domain}-b"
  call_in_domain "${domain}-b" "${domain}-a"
done

P7_RUNTIME_REVISION="${runtime_revision}" \
P7_OLD_B01_ROOT_CERT="${old_root}" \
P7_NEW_B01_ROOT_CERT="${new_root}" \
FEDERATION_P7_AUTHZ_EXPECTATION=revoked \
  tests/federation/p7-rotation-matrix.sh post-old-root-removal

printf 'PASS P7 upgrade matrix: active-canaries=%s; exact control/data-plane versions, flags, semantic MeshConfig, in-domain routes, GitOps revision, rotated-root trust, pass-through, SNI/SAN, original peer, and secure-revoked authorization\n' \
  "${P7_ACTIVE_CANARIES:-none}"
