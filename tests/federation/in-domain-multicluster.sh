#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

fail() {
  printf 'FAIL P2 in-domain multicluster: %s\n' "$*" >&2
  exit 1
}

for command_name in docker jq kubectl; do
  federation_require_cmd "${command_name}"
done

stopped_clusters=()
recover_stopped_clusters() {
  local cluster
  local context
  local namespace
  local app
  [[ -n "${stopped_clusters[*]-}" ]] || return 0
  for cluster in "${stopped_clusters[@]}"; do
    docker start "$(federation_expected_node_container "${cluster}")" >/dev/null 2>&1 || true
    context="$(federation_kind_context "${cluster}")"
    kubectl --context "${context}" wait --for=condition=Ready nodes --all --timeout=300s >/dev/null 2>&1 || true
    namespace="$(federation_cluster_app_namespace "${cluster}")"
    app="$(federation_cluster_app_name "${cluster}")"
    kubectl --context "${context}" -n istio-system rollout status deployment/istiod --timeout=240s >/dev/null 2>&1 || true
    kubectl --context "${context}" -n "${namespace}" rollout status "deployment/${app}" --timeout=240s >/dev/null 2>&1 || true
  done
}
trap recover_stopped_clusters EXIT

client_pod() {
  local cluster="$1"
  local context
  local namespace
  local app
  context="$(federation_kind_context "${cluster}")"
  namespace="$(federation_cluster_app_namespace "${cluster}")"
  app="$(federation_cluster_app_name "${cluster}")"
  kubectl --context "${context}" -n "${namespace}" get pod -l "app=${app}-client" -o jsonpath='{.items[0].metadata.name}'
}

call_service() {
  local cluster="$1"
  local service="$2"
  local probe_id="$3"
  local namespace
  local pod
  namespace="$(federation_cluster_app_namespace "${cluster}")"
  pod="$(client_pod "${cluster}")"
  kubectl --context "$(federation_kind_context "${cluster}")" -n "${namespace}" exec "${pod}" -c curl -- \
    curl --fail --silent --show-error --max-time 10 \
    -H 'Connection: close' -H "X-Mesh-Loop-Probe-ID: ${probe_id}" \
    "http://${service}.${namespace}.svc.cluster.local/"
}

ha_endpoint_count() {
  local source="$1"
  local namespace
  local app
  local pod
  namespace="$(federation_cluster_app_namespace "${source}")"
  app="$(federation_cluster_app_name "${source}")"
  pod="$(client_pod "${source}")"
  "$(federation_istioctl)" --context "$(federation_kind_context "${source}")" \
    proxy-config endpoints "${pod}.${namespace}" \
    --cluster "outbound|80||${app}.${namespace}.svc.cluster.local" -o json 2>/dev/null | \
    jq '[.[].hostStatuses[]] | length'
}

wait_for_ha_endpoint_count() {
  local source="$1"
  local expected="$2"
  local attempts="$3"
  local count
  for _ in $(seq 1 "${attempts}"); do
    count="$(ha_endpoint_count "${source}")" || count='0'
    if [[ "${expected}" == 'two' && "${count}" -ge 2 ]] || [[ "${expected}" == 'one' && "${count}" == '1' ]]; then
      return
    fi
    sleep 2
  done
  fail "${source} HA EDS did not converge to ${expected} endpoint state"
}

metallb_ready_container_ids() {
  local cluster="$1"
  local context
  context="$(federation_kind_context "${cluster}")"
  kubectl --context "${context}" --request-timeout=10s -n metallb-system \
    get pods -l 'component in (controller,speaker)' -o json | jq -r '
      def ready_id($component):
        [.items[] | select(.metadata.labels.component == $component)
          | .status.containerStatuses[]? | select(.ready == true) | .containerID]
        | if length == 1 then .[0] else "" end;
      [ready_id("controller"), ready_id("speaker")] | @tsv'
}

wait_for_metallb_webhook() {
  local cluster="$1"
  local before_controller_id="$2"
  local before_speaker_id="$3"
  local context
  local manifest
  local ids
  local controller_id
  local speaker_id
  local stable_controller_id=''
  local stable_speaker_id=''
  local stable_successes=0
  context="$(federation_kind_context "${cluster}")"
  manifest="${ROOT_DIR}/gitops/federation/platform/${cluster}/metallb-pool.yaml"

  for _ in {1..60}; do
    ids="$(metallb_ready_container_ids "${cluster}" 2>/dev/null)" || ids=''
    IFS=$'\t' read -r controller_id speaker_id <<<"${ids}"
    if [[ -n "${controller_id}" && -n "${speaker_id}" && \
      "${controller_id}" != "${before_controller_id}" && \
      "${speaker_id}" != "${before_speaker_id}" ]] && \
      kubectl --context "${context}" --request-timeout=10s \
        apply --dry-run=server -f "${manifest}" >/dev/null 2>&1; then
      if [[ "${controller_id}" == "${stable_controller_id}" && \
        "${speaker_id}" == "${stable_speaker_id}" ]]; then
        stable_successes=$((stable_successes + 1))
      else
        stable_controller_id="${controller_id}"
        stable_speaker_id="${speaker_id}"
        stable_successes=1
      fi
      (( stable_successes >= 3 )) && return 0
    else
      stable_controller_id=''
      stable_speaker_id=''
      stable_successes=0
    fi
    sleep 5
  done
  fail "${cluster} MetalLB post-restart pod generation and validating webhook did not stabilize"
}

probe_exact_endpoint() {
  local source="$1"
  local destination="$2"
  local app
  local namespace
  local service
  local probe_id
  local expected_identity
  local response
  local route_ready='false'

  app="$(federation_cluster_app_name "${source}")"
  namespace="$(federation_cluster_app_namespace "${source}")"
  service="${app}-${destination}"
  probe_id="p2-${source}-to-${destination}-$$-$(date +%s)"
  # A restarted cluster can report Ready before the peer Istiod has rebuilt its
  # remote registry and east-west route. Gate recovery on the route itself.
  for _ in $(seq 1 90); do
    if response="$(call_service "${source}" "${service}" "${probe_id}" 2>/dev/null)"; then
      route_ready='true'
      break
    fi
    sleep 2
  done
  [[ "${route_ready}" == 'true' ]] || fail "${source}->${destination} exact endpoint route did not recover within 180s"
  [[ "${response}" == *"\"cluster\":\"${destination}\""* ]] || \
    fail "${source}->${destination} returned an ambiguous marker: ${response}"

  expected_identity="spiffe://$(federation_cluster_trust_domain "${source}")/ns/${namespace}/sa/${app}"
  for _ in {1..20}; do
    if kubectl --context "$(federation_kind_context "${destination}")" -n "${namespace}" \
      logs -l "app=${app}" -c istio-proxy --since=5m --prefix | \
      grep -F "probe=${probe_id}" | grep -Fq "downstream_peer=${expected_identity}"; then
      printf '%s -> %s marker=%s peer=%s probe=%s\n' "${source}" "${destination}" "${destination}" "${expected_identity}" "${probe_id}"
      return
    fi
    sleep 1
  done
  fail "${source}->${destination} lacks probe-bound destination identity evidence"
}

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  context="$(federation_kind_context "${cluster}")"
  expected_mesh="$(federation_cluster_mesh_id "${cluster}")"
  expected_td="$(federation_cluster_trust_domain "${cluster}")"
  mesh_config="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  grep -Fq "trustDomain: ${expected_td}" <<<"${mesh_config}" || fail "${cluster} effective trust domain is not ${expected_td}"
  grep -Fq "meshId: ${expected_mesh}" <<<"${mesh_config}" || fail "${cluster} effective mesh ID is not ${expected_mesh}"
  grep -Fq 'PROXY_CONFIG_XDS_AGENT: "true"' <<<"${mesh_config}" || fail "${cluster} effective proxy metadata lacks XDS-agent flag"

  multiroot="$(kubectl --context "${context}" -n istio-system get pod -l app=istiod -o json | \
    jq -r '[.items[].spec.containers[].env[]? | select(.name == "ISTIO_MULTIROOT_MESH") | .value] | first // ""')"
  [[ "${multiroot}" == 'true' ]] || fail "${cluster} Istiod lacks ISTIO_MULTIROOT_MESH=true"
  namespace_network="$(kubectl --context "${context}" get namespace istio-system -o jsonpath='{.metadata.labels.topology\.istio\.io/network}')"
  [[ "${namespace_network}" == "$(federation_cluster_mesh_network "${cluster}")" ]] || \
    fail "${cluster} istio-system network label is not exact"
  if grep -Eq 'caCertificates:|b01\.mesh\.local' <<<"${mesh_config}" && [[ "${expected_td}" == "${FEDERATION_B02_TRUST_DOMAIN}" ]]; then
    fail "${cluster} effective mesh config contains B01 foreign trust"
  fi
  if grep -Eq 'caCertificates:|b02\.mesh\.local' <<<"${mesh_config}" && [[ "${expected_td}" == "${FEDERATION_B01_TRUST_DOMAIN}" ]]; then
    fail "${cluster} effective mesh config contains B02 foreign trust"
  fi
  if grep -Fq 'trustDomainAliases:' <<<"${mesh_config}"; then
    fail "${cluster} effective mesh config contains a prohibited trust-domain alias field"
  fi

  namespace="$(federation_cluster_app_namespace "${cluster}")"
  app="$(federation_cluster_app_name "${cluster}")"
  pods="$(kubectl --context "${context}" -n "${namespace}" get pods -l "app in (${app},${app}-client)" -o json)"
  [[ "$(jq '.items | length' <<<"${pods}")" == '2' ]] || fail "${cluster} does not have exactly two P2 workload pods"
  [[ "$(jq '[.items[] | select(any(((.spec.containers // []) + (.spec.initContainers // []))[]; .name == "istio-proxy"))] | length' <<<"${pods}")" == '2' ]] || \
    fail "${cluster} workload pods do not both have sidecars"
  for pod in $(jq -r '.items[].metadata.name' <<<"${pods}"); do
    proxy_xds_agent="$(kubectl --context "${context}" -n "${namespace}" get pod "${pod}" -o json | \
      jq -r '[((.spec.containers // []) + (.spec.initContainers // []))[] | select(.name == "istio-proxy") | .env[]? | select(.name == "PROXY_CONFIG_XDS_AGENT") | .value] | first // ""')"
    [[ "${proxy_xds_agent}" == 'true' ]] || \
      fail "${cluster}/${pod} lacks effective PROXY_CONFIG_XDS_AGENT=true"
  done
  client="$(client_pod "${cluster}")"
  bootstrap_metadata="$("$(federation_istioctl)" --context "${context}" proxy-config bootstrap "${client}.${namespace}" -o json | \
    jq -c '[.. | objects | select(has("node") and (.node | has("metadata"))) | .node.metadata][0]')"
  [[ "$(jq -r '.MESH_ID // ""' <<<"${bootstrap_metadata}")" == "${expected_mesh}" ]] || fail "${cluster} proxy bootstrap mesh ID is not effective"
  [[ "$(jq -r '.CLUSTER_ID // ""' <<<"${bootstrap_metadata}")" == "${cluster}" ]] || fail "${cluster} proxy bootstrap cluster ID is not effective"
  [[ "$(jq -r '.NETWORK // ""' <<<"${bootstrap_metadata}")" == "$(federation_cluster_mesh_network "${cluster}")" ]] || \
    fail "${cluster} proxy bootstrap network is not effective"

  [[ "$(kubectl --context "${context}" get namespace -l istio.io/dataplane-mode=ambient -o json | jq '.items | length')" == '0' ]] || \
    fail "${cluster} has ambient namespace enrollment"
  if kubectl --context "${context}" get pods -A -o json | jq -e '.items[] | select((.metadata.name | ascii_downcase | test("ztunnel|waypoint")))' >/dev/null; then
    fail "${cluster} contains ztunnel or waypoint"
  fi

  peer="$(federation_cluster_peer "${cluster}")"
  remote_names="$(kubectl --context "${context}" -n istio-system get secrets -l 'istio/multiCluster=true' -o json | jq -r '[.items[].metadata.name] | sort | join(" ")')"
  [[ "${remote_names}" == "istio-remote-secret-${peer}" ]] || fail "${cluster} remote-secret inventory is not exactly ${peer}"
  kubectl --context "${context}" -n istio-system get "secret/istio-remote-secret-${peer}" -o json | \
    jq -e '.metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"] == null' >/dev/null || \
    fail "${cluster} remote discovery credential is copied into a metadata annotation"
  p3_objects="$(kubectl --context "${context}" get serviceentry,authorizationpolicy -A -o json | jq '.items | length')"
  [[ "${p3_objects}" == '0' ]] || fail "${cluster} contains a P3 trust import or authorization object"
  ha_policy="$(kubectl --context "${context}" -n "${namespace}" get destinationrule,virtualservice -o json)"
  [[ "$(jq '.items | length' <<<"${ha_policy}")" == '2' ]] || fail "${cluster} does not have exactly two domain-local HA policy objects"
  [[ "$(jq -r '[.items[].metadata.name] | unique | join(" ")' <<<"${ha_policy}")" == "${app}-ha" ]] || \
    fail "${cluster} HA policy names are not exact"
  [[ "$(jq -r '[.items[] | select(.kind == "DestinationRule") | .spec.host][0]' <<<"${ha_policy}")" == "${app}.${namespace}.svc.cluster.local" ]] || \
    fail "${cluster} destination rule is not scoped to the aggregate in-domain service"
  [[ "$(jq -r '[.items[] | select(.kind == "VirtualService") | .spec.http[0].retries.attempts][0]' <<<"${ha_policy}")" == '3' ]] || \
    fail "${cluster} aggregate service does not have the bounded HA retry policy"
done
[[ "$(kubectl --context kind-mgmt get secrets -A -l 'istio/multiCluster=true' -o json | jq '.items | length')" == '0' ]] || \
  fail 'mgmt contains a mesh-discovery credential'
[[ "$(kubectl --context kind-mgmt get namespace istio-system --ignore-not-found -o name | wc -l | tr -d ' ')" == '0' ]] || \
  fail 'mgmt contains an Istio control-plane namespace'
mgmt_non_control_pods="$(kubectl --context kind-mgmt get pods -A -o json | \
  jq '[.items[] | select(.metadata.namespace | test("^(kube-system|kube-public|kube-node-lease|default|local-path-storage)$") | not)] | length')"
[[ "${mgmt_non_control_pods}" == '0' ]] || fail 'mgmt contains an application or mesh pod'

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  peer="$(federation_cluster_peer "${cluster}")"
  network="$(federation_cluster_network "${cluster}")"
  expected_containers="$(printf '%s\n%s\n' "$(federation_expected_node_container "${cluster}")" "$(federation_expected_node_container "${peer}")" | sort)"
  actual_containers="$(docker network inspect "${network}" --format '{{range .Containers}}{{println .Name}}{{end}}' | sed '/^$/d' | sort)"
  [[ "${actual_containers}" == "${expected_containers}" ]] || fail "${network} contains a cross-domain or unexpected container"
done

for domain_prefix in b01 b02; do
  probe_exact_endpoint "${domain_prefix}-a" "${domain_prefix}-a"
  probe_exact_endpoint "${domain_prefix}-a" "${domain_prefix}-b"
  probe_exact_endpoint "${domain_prefix}-b" "${domain_prefix}-b"
  probe_exact_endpoint "${domain_prefix}-b" "${domain_prefix}-a"
done

for lost in b01-a b02-a; do
  source="$(federation_cluster_peer "${lost}")"
  namespace="$(federation_cluster_app_namespace "${source}")"
  app="$(federation_cluster_app_name "${source}")"
  federation_target_cluster_owned "${lost}" || fail "${lost} is not provably federation-owned before failover"
  metallb_ids_before="$(metallb_ready_container_ids "${lost}")"
  IFS=$'\t' read -r metallb_controller_id_before metallb_speaker_id_before <<<"${metallb_ids_before}"
  [[ -n "${metallb_controller_id_before}" && -n "${metallb_speaker_id_before}" ]] || \
    fail "${lost} MetalLB pod generation is not Ready before cluster loss"
  wait_for_ha_endpoint_count "${source}" two 30
  stopped_clusters+=("${lost}")
  docker stop "$(federation_expected_node_container "${lost}")" >/dev/null
  # Istio retains last-known remote EDS when the peer API disappears. Do not
  # misreport that stale gateway endpoint as removed; prove effective traffic
  # continuity through the surviving locality with new connections instead.
  sleep 10
  retained_endpoints="$(ha_endpoint_count "${source}")" || retained_endpoints='0'
  [[ "${retained_endpoints}" -ge 1 ]] || fail "${source} lost every HA endpoint after ${lost} cluster loss"
  for attempt in {1..5}; do
    probe_id="p2-${lost}-down-ha-${attempt}-$$-$(date +%s)"
    response="$(call_service "${source}" "${app}" "${probe_id}")" || \
      fail "${source} HA request ${attempt}/5 failed after ${lost} cluster loss"
    [[ "${response}" == *"\"cluster\":\"${source}\""* ]] || \
      fail "${source} HA request ${attempt}/5 selected a non-surviving marker after ${lost} loss: ${response}"
  done
  printf '%s loss retained_eds_hosts=%s survivor=%s successful_new_connections=5\n' \
    "${lost}" "${retained_endpoints}" "${source}"

  federation_start_cluster_container "${lost}"
  federation_wait_for_cluster_ready "${lost}"
  lost_context="$(federation_kind_context "${lost}")"
  wait_for_metallb_webhook "${lost}" "${metallb_controller_id_before}" "${metallb_speaker_id_before}"
  kubectl --context "${lost_context}" -n istio-system rollout status deployment/istiod --timeout=240s >/dev/null
  kubectl --context "${lost_context}" -n "${namespace}" rollout status "deployment/${app}" --timeout=240s >/dev/null
  wait_for_ha_endpoint_count "${source}" two 120
  probe_exact_endpoint "${source}" "${lost}"
done

trap - EXIT
printf 'PASS P2 in-domain multicluster: effective Istiod/proxy state; exact remote graph; probe-bound A/A, A/B, B/B, B/A identities; and bounded full-cluster failover/recovery\n'
