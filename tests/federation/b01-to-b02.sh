#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

fail() {
  printf 'FAIL P3 B01-to-B02 route: %s\n' "$*" >&2
  exit 1
}

for command_name in base64 date docker jq kubectl openssl rg; do
  federation_require_cmd "${command_name}"
done
istioctl="$(federation_istioctl)"
[[ -x "${istioctl}" ]] || fail 'pinned istioctl is absent'

workload_pod() {
  local cluster="$1"
  local app="$2"
  kubectl --context "$(federation_kind_context "${cluster}")" -n "$(federation_cluster_app_namespace "${cluster}")" \
    get pod -l "app=${app}" -o jsonpath='{.items[0].metadata.name}'
}

expected_root_fingerprint() {
  local domain="$1"
  local root
  root="$(federation_state_dir)/pki/${domain}/root-cert.pem"
  [[ -s "${root}" ]] || fail "${domain} local public root is absent"
  openssl x509 -in "${root}" -noout -fingerprint -sha256 | sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]'
}

assert_single_local_root() {
  local cluster="$1"
  local namespace="$2"
  local pod="$3"
  local expected_fingerprint="$4"
  local root_stream_count
  local default_stream_count
  local root_pem
  local certificate_count
  local actual_fingerprint

  # Stream-filter public validation material. Never retain or persist the full
  # secret dump, which also contains the workload private key.
  root_stream_count="$("${istioctl}" --context "$(federation_kind_context "${cluster}")" \
    proxy-config secret "${pod}.${namespace}" -o json | \
    jq '[.dynamicActiveSecrets[]? | select(.name == "ROOTCA")] | length')"
  default_stream_count="$("${istioctl}" --context "$(federation_kind_context "${cluster}")" \
    proxy-config secret "${pod}.${namespace}" -o json | \
    jq '[.dynamicActiveSecrets[]? | select(.name == "default")] | length')"
  [[ "${root_stream_count}" == '1' ]] || fail "${cluster}/${pod} does not have exactly one ROOTCA SDS stream"
  [[ "${default_stream_count}" == '1' ]] || fail "${cluster}/${pod} does not have exactly one default workload SDS stream"
  root_pem="$("${istioctl}" --context "$(federation_kind_context "${cluster}")" \
    proxy-config secret "${pod}.${namespace}" -o json | \
    jq -r '.dynamicActiveSecrets[] | select(.name == "ROOTCA") | .secret.validationContext.trustedCa.inlineBytes' | \
    base64 --decode)"
  certificate_count="$(grep -c -- '-----BEGIN CERTIFICATE-----' <<<"${root_pem}")"
  [[ "${certificate_count}" == '1' ]] || fail "${cluster}/${pod} ROOTCA contains ${certificate_count} certificates instead of one local root"
  actual_fingerprint="$(openssl x509 -noout -fingerprint -sha256 <<<"${root_pem}" | \
    sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]')"
  [[ "${actual_fingerprint}" == "${expected_fingerprint}" ]] || \
    fail "${cluster}/${pod} ROOTCA fingerprint is not its domain-local root"
}

assert_edge_network() {
  local owner="$1"
  local network
  local expected_containers
  local actual_containers
  local container
  local priority

  network="$(federation_p3_edge_network "${owner}")"
  federation_docker_network_exists "${network}" || fail "${network} is absent"
  [[ "$(federation_docker_network_subnet "${network}")" == "$(federation_p3_edge_network_subnet "${owner}")" ]] || \
    fail "${network} subnet drifted"
  expected_containers="$(printf '%s\n' b01-a-control-plane b01-b-control-plane "$(federation_expected_node_container "${owner}")" | sort)"
  actual_containers="$(docker network inspect "${network}" --format '{{range .Containers}}{{println .Name}}{{end}}' | sed '/^$/d' | sort)"
  [[ "${actual_containers}" == "${expected_containers}" ]] || fail "${network} does not contain exactly both B01 nodes and ${owner}"
  while IFS= read -r container; do
    priority="$(docker inspect -f "{{with index .NetworkSettings.Networks \"${network}\"}}{{.GwPriority}}{{end}}" "${container}")"
    [[ "${priority}" == '-1' ]] || fail "${container} has gateway priority ${priority} on ${network}; expected -1"
  done <<<"${actual_containers}"
}

assert_import_export() {
  local source="$1"
  local owner="$2"
  local source_context
  local owner_context
  local host
  local gateway_ip
  local vip
  local service_entry
  local destination_rule
  local export_data
  local external_ip

  source_context="$(federation_kind_context "${source}")"
  owner_context="$(federation_kind_context "${owner}")"
  host="$(federation_p3_service_host "${owner}")"
  gateway_ip="$(federation_p3_gateway_ip "${owner}")"
  vip="$(federation_p3_service_vip "${owner}")"
  # The ServiceEntry name is the first DNS label, not the owner name.
  service_entry="$(kubectl --context "${source_context}" -n checkout get serviceentry "${host%%.*}" -o json)"
  destination_rule="$(kubectl --context "${source_context}" -n checkout get destinationrule "${host%%.*}-federation" -o json)"
  export_data="$(kubectl --context "${owner_context}" -n pricing get configmap "federation-export-${host%%.*}" -o json)"

  [[ "$(jq -r '.spec.hosts | join(" ")' <<<"${service_entry}")" == "${host}" ]] || fail "${source}/${host} import host drifted"
  [[ "$(jq -r '.spec.addresses | join(" ")' <<<"${service_entry}")" == "${vip}" ]] || fail "${source}/${host} import VIP drifted"
  [[ "$(jq -r '.spec.endpoints[0].address' <<<"${service_entry}")" == "${gateway_ip}" ]] || fail "${source}/${host} gateway address drifted"
  [[ "$(jq -r '.spec.endpoints[0].ports.http' <<<"${service_entry}")" == '15443' ]] || fail "${source}/${host} gateway port drifted"
  [[ "$(jq -r '.spec.trafficPolicy.tls.mode' <<<"${destination_rule}")" == 'ISTIO_MUTUAL' ]] || fail "${source}/${host} is not ISTIO_MUTUAL"
  [[ "$(jq -r '.spec.trafficPolicy.tls.sni' <<<"${destination_rule}")" == "outbound_.80_._.${host}" ]] || fail "${source}/${host} SNI drifted"
  [[ "$(jq -r '.spec.trafficPolicy.tls.subjectAltNames | join(" ")' <<<"${destination_rule}")" == 'spiffe://b02.mesh.local/ns/pricing/sa/pricing' ]] || \
    fail "${source}/${host} SAN pin drifted"
  [[ "$(jq -r '.data.host' <<<"${export_data}")" == "${host}" ]] || fail "${owner} export host does not match B01 import"
  [[ "$(jq -r '.data.encodedSNI' <<<"${export_data}")" == "outbound_.80_._.${host}" ]] || fail "${owner} export SNI does not match B01 import"
  [[ "$(jq -r '.data.serverSAN' <<<"${export_data}")" == 'spiffe://b02.mesh.local/ns/pricing/sa/pricing' ]] || fail "${owner} export SAN does not match B01 import"
  external_ip="$(kubectl --context "${owner_context}" -n istio-system get service "istio-federation-gateway-${owner}" \
    -o jsonpath='{.status.loadBalancer.ingress[0].ip}')"
  [[ "${external_ip}" == "${gateway_ip}" ]] || fail "${owner} edge gateway address is not effective"
}

assert_effective_source_cluster() {
  local source="$1"
  local owner="$2"
  local client="$3"
  local host
  local gateway_ip
  local cluster_json
  local endpoint_json
  local endpoint_set
  local unhealthy_count

  host="$(federation_p3_service_host "${owner}")"
  gateway_ip="$(federation_p3_gateway_ip "${owner}")"
  cluster_json="$("${istioctl}" --context "$(federation_kind_context "${source}")" \
    proxy-config cluster "${client}.checkout" --fqdn "${host}" -o json)"
  grep -Fq 'type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.UpstreamTlsContext' <<<"${cluster_json}" || \
    fail "${source}/${host} effective cluster is not TLS-originating"
  grep -Fq '"name": "default"' <<<"${cluster_json}" || fail "${source}/${host} effective cluster lacks default SDS"
  grep -Fq '"name": "ROOTCA"' <<<"${cluster_json}" || fail "${source}/${host} effective cluster lacks ROOTCA SDS"
  grep -Fq "\"sni\": \"outbound_.80_._.${host}\"" <<<"${cluster_json}" || fail "${source}/${host} effective SNI drifted"
  grep -Fq 'spiffe://b02.mesh.local/ns/pricing/sa/pricing' <<<"${cluster_json}" || fail "${source}/${host} effective SAN pin drifted"
  endpoint_json="$("${istioctl}" --context "$(federation_kind_context "${source}")" \
    proxy-config endpoints "${client}.checkout" --cluster "outbound|80||${host}" -o json)"
  endpoint_set="$(jq -r '[.[].hostStatuses[]?.address.socketAddress | "\(.address):\(.portValue)"] | unique | join(" ")' <<<"${endpoint_json}")"
  [[ "${endpoint_set}" == "${gateway_ip}:15443" ]] || \
    fail "${source}/${host} effective endpoint set is ${endpoint_set:-empty}; expected only ${gateway_ip}:15443"
  unhealthy_count="$(jq '[.[].hostStatuses[]? | select(.healthStatus.edsHealthStatus != "HEALTHY")] | length' <<<"${endpoint_json}")"
  [[ "${unhealthy_count}" == '0' ]] || fail "${source}/${host} declared gateway endpoint is not healthy"
}

assert_gateway_listener() {
  local owner="$1"
  local host
  local context
  local gateway_pod
  local listener_json
  local matching_chain_count
  local target_cluster

  host="$(federation_p3_service_host "${owner}")"
  context="$(federation_kind_context "${owner}")"
  gateway_pod="$(kubectl --context "${context}" -n istio-system get pod -l istio=eastwestgateway -o jsonpath='{.items[0].metadata.name}')"
  [[ -n "${gateway_pod}" ]] || fail "${owner} east-west gateway pod is absent"
  listener_json="$("${istioctl}" --context "${context}" proxy-config listener "${gateway_pod}.istio-system" --port 15443 -o json)"
  [[ "$(jq '[.[].listenerFilters[]? | select(.name == "envoy.filters.listener.tls_inspector")] | length' <<<"${listener_json}")" -ge 1 ]] || \
    fail "${owner} listener lacks tls_inspector"
  matching_chain_count="$(jq --arg sni "outbound_.80_._.${host}" \
    '[.[].filterChains[]? | select((.filterChainMatch.serverNames // []) | index($sni))] | length' <<<"${listener_json}")"
  [[ "${matching_chain_count}" == '1' ]] || fail "${owner} listener has ${matching_chain_count} chains for the exact encoded SNI"
  target_cluster="$(jq -r --arg sni "outbound_.80_._.${host}" \
    '[.[].filterChains[]? | select((.filterChainMatch.serverNames // []) | index($sni)) | .filters[]? | select(.name == "envoy.filters.network.tcp_proxy") | .typedConfig.cluster][0] // ""' \
    <<<"${listener_json}")"
  [[ "${target_cluster}" == "outbound_.80_._.${host}" ]] || \
    fail "${owner} exact SNI does not TCP-forward to its exact service cluster"
  if grep -Eqi 'DownstreamTlsContext|downstream_tls_context|downstreamTlsContext|tlsCertificateSdsSecretConfigs|tls_certificate_sds_secret_configs|validationContextSdsSecretConfig|envoy.filters.network.http_connection_manager' <<<"${listener_json}"; then
    fail "${owner} listener contains a downstream TLS or SDS server credential"
  fi
}

probe_tls_verification_failure() {
  local source="$1"
  local owner="$2"
  local client="$3"
  local destination_pod="$4"
  local source_context
  local owner_context
  local host
  local vip
  local probe_id
  local before_logs
  local after_logs
  local response
  local call_status
  local access_line=''
  local gateway_pod
  local gateway_since
  local gateway_line=''
  local destination_ip
  local gateway_ip
  local destination_state_before
  local destination_state_after

  source_context="$(federation_kind_context "${source}")"
  owner_context="$(federation_kind_context "${owner}")"
  host="$(federation_p3_service_host "${owner}")"
  vip="$(federation_p3_service_vip "${owner}")"
  gateway_ip="$(federation_p3_gateway_ip "${owner}")"
  gateway_pod="$(kubectl --context "${owner_context}" -n istio-system get pod \
    -l istio=eastwestgateway -o jsonpath='{.items[0].metadata.name}')"
  destination_ip="$(kubectl --context "${owner_context}" -n pricing get pod "${destination_pod}" -o jsonpath='{.status.podIP}')"
  destination_state_before="$(kubectl --context "${owner_context}" -n pricing get pod "${destination_pod}" -o json | \
    jq -r '.metadata.uid + ":" + (([.status.containerStatuses[]? | select(.name == "echo") | .restartCount][0] // 0) | tostring)')"
  probe_id="p3-${source}-to-${owner}-$$-$(date +%s)"
  before_logs="$(kubectl --context "${owner_context}" -n pricing logs "${destination_pod}" -c echo 2>/dev/null || true)"
  gateway_since="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
  set +e
  response="$(kubectl --context "${source_context}" -n checkout exec "${client}" -c curl -- \
    curl --silent --show-error --max-time 20 \
    --resolve "${host}:80:${vip}" \
    -H 'Connection: close' -H "X-Mesh-Loop-Probe-ID: ${probe_id}" \
    --write-out $'\nHTTP_CODE=%{http_code}\n' "http://${host}/" 2>&1)"
  call_status=$?
  set -e
  [[ "${call_status}" == '0' ]] || fail "${source}->${host} curl transport failed: ${response}"
  [[ "$(grep -c '^HTTP_CODE=503$' <<<"${response}")" == '1' ]] || fail "${source}->${host} did not return exactly one HTTP 503: ${response}"
  if grep -Eqi 'could not resolve|no such host|connection refused|timed out|timeout|HTTP_CODE=000|cluster_not_found|route_not_found|[[:space:]]NR[[:space:]]' <<<"${response}"; then
    fail "${source}->${host} failed by DNS/NR/refusal/timeout instead of TLS verification"
  fi
  for _ in $(seq 1 20); do
    access_line="$(kubectl --context "${source_context}" -n checkout logs "${client}" -c istio-proxy --since=5m 2>/dev/null | \
      grep -F "probe=${probe_id}" | tail -n 1 || true)"
    [[ -n "${access_line}" ]] && break
    sleep 1
  done
  [[ -n "${access_line}" ]] || fail "${source}->${host} lacks probe-correlated source sidecar evidence"
  grep -Fq 'code=503' <<<"${access_line}" || fail "${source}->${host} source sidecar did not record 503"
  grep -Fq "upstream=${gateway_ip}:15443" <<<"${access_line}" || \
    fail "${source}->${host} source sidecar did not select the declared B02 gateway"
  grep -Eqi 'CERTIFICATE_VERIFY_FAILED|certificate verify failed|unknown ca|TLS_error|TLS error' <<<"${access_line} ${response}" || \
    fail "${source}->${host} 503 is not an exact TLS-verification failure"
  if grep -Eqi 'cluster_not_found|route_not_found|upstream_reset_before_response_started\{connection_failure|connection refused|timed out|timeout|[[:space:]]NR[[:space:]]' <<<"${access_line}"; then
    fail "${source}->${host} source sidecar recorded routing/refusal/timeout rather than TLS verification"
  fi
  for _ in $(seq 1 20); do
    gateway_line="$(kubectl --context "${owner_context}" -n istio-system logs "${gateway_pod}" -c istio-proxy \
      --since-time "${gateway_since}" 2>/dev/null | grep -F "upstream=${destination_ip}:8080" | tail -n 1 || true)"
    [[ -n "${gateway_line}" ]] && break
    sleep 1
  done
  [[ -n "${gateway_line}" ]] || \
    fail "${source}->${host} lacks gateway-side connection evidence to ${destination_ip}:8080"
  after_logs="$(kubectl --context "${owner_context}" -n pricing logs "${destination_pod}" -c echo 2>/dev/null || true)"
  destination_state_after="$(kubectl --context "${owner_context}" -n pricing get pod "${destination_pod}" -o json | \
    jq -r '.metadata.uid + ":" + (([.status.containerStatuses[]? | select(.name == "echo") | .restartCount][0] // 0) | tostring)')"
  [[ "${after_logs}" == "${before_logs}" ]] || fail "${source}->${host} reached the B02 application despite local-only roots"
  [[ "${destination_state_after}" == "${destination_state_before}" ]] || \
    fail "${source}->${host} destination Pod UID or application restart count changed during the probe"
  printf '%s -> %s HTTP=503 reason=TLS-verification app-log=unchanged\n' "${source}" "${host}"
}

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  federation_wait_for_target_conformance "${cluster}" 30 || fail "${cluster} is not an exact conforming federation target"
  context="$(federation_kind_context "${cluster}")"
  mesh_config="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  if grep -Eq 'caCertificates:|trustDomainAliases:' <<<"${mesh_config}"; then
    fail "${cluster} does not retain local-only, non-aliased trust"
  fi
  remote_names="$(kubectl --context "${context}" -n istio-system get secrets -l 'istio/multiCluster=true' -o json | \
    jq -r '[.items[].metadata.name] | sort | join(" ")')"
  [[ "${remote_names}" == "istio-remote-secret-$(federation_cluster_peer "${cluster}")" ]] || \
    fail "${cluster} contains a missing or cross-domain discovery credential"
  authz_count="$(kubectl --context "${context}" get authorizationpolicy -A -o json | jq '.items | length')"
  [[ "${authz_count}" == '0' ]] || fail "${cluster} contains P4 authorization state"
done

for source in b01-a b01-b; do
  source_node="$(federation_expected_node_container "${source}")"
  for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
    federation_node_attached_to_network "${source_node}" "$(federation_cluster_network "${owner}")" && \
      fail "${source_node} is directly attached to ${owner}'s internal Docker network"
  done
done

for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  assert_edge_network "${owner}"
  assert_gateway_listener "${owner}"
done

b01_root_fingerprint="$(expected_root_fingerprint b01)"
b02_root_fingerprint="$(expected_root_fingerprint b02)"
client_b01_a="$(workload_pod b01-a checkout-client)"
client_b01_b="$(workload_pod b01-b checkout-client)"
destination_b02_a="$(workload_pod b02-a pricing)"
destination_b02_b="$(workload_pod b02-b pricing)"
gateway_b02_a="$(kubectl --context kind-b02-a -n istio-system get pod -l istio=eastwestgateway -o jsonpath='{.items[0].metadata.name}')"
gateway_b02_b="$(kubectl --context kind-b02-b -n istio-system get pod -l istio=eastwestgateway -o jsonpath='{.items[0].metadata.name}')"
assert_single_local_root b01-a checkout "${client_b01_a}" "${b01_root_fingerprint}"
assert_single_local_root b01-b checkout "${client_b01_b}" "${b01_root_fingerprint}"
assert_single_local_root b02-a pricing "${destination_b02_a}" "${b02_root_fingerprint}"
assert_single_local_root b02-b pricing "${destination_b02_b}" "${b02_root_fingerprint}"
assert_single_local_root b02-a istio-system "${gateway_b02_a}" "${b02_root_fingerprint}"
assert_single_local_root b02-b istio-system "${gateway_b02_b}" "${b02_root_fingerprint}"

for source in b01-a b01-b; do
  if [[ "${source}" == 'b01-a' ]]; then
    client="${client_b01_a}"
  else
    client="${client_b01_b}"
  fi
  for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
    if [[ "${owner}" == 'b02-a' ]]; then
      destination="${destination_b02_a}"
    else
      destination="${destination_b02_b}"
    fi
    assert_import_export "${source}" "${owner}"
    assert_effective_source_cluster "${source}" "${owner}" "${client}"
    probe_tls_verification_failure "${source}" "${owner}" "${client}" "${destination}"
  done
done

for source in b01-a b01-b; do
  context="$(federation_kind_context "${source}")"
  p3_entries="$(kubectl --context "${context}" -n checkout get serviceentry -l mesh-loop.dev/work-package=p3 -o json | jq -r '[.items[].metadata.name] | sort | join(" ")')"
  [[ "${p3_entries}" == 'pricing-b02-a pricing-b02-b' ]] || fail "${source} import inventory is not exact"
  if kubectl --context "${context}" get configmap -A -l mesh-loop.dev/direction=b02-to-b01 -o json | jq -e '.items | length > 0' >/dev/null; then
    fail "${source} contains reverse federation desired state"
  fi
done
for owner in "${FEDERATION_P3_EDGE_OWNERS[@]}"; do
  context="$(federation_kind_context "${owner}")"
  [[ "$(kubectl --context "${context}" get serviceentry -A -o json | jq '.items | length')" == '0' ]] || \
    fail "${owner} contains a B02 import or dynamic cross-domain route"
done
[[ "$(kubectl --context kind-mgmt get secrets -A -l 'istio/multiCluster=true' -o json | jq '.items | length')" == '0' ]] || \
  fail 'mgmt contains a mesh-discovery credential'

printf 'PASS P3 B01-to-B02 route: four exact TLS-verification 503s; unchanged B02 apps; exact outbound/gateway/SDS state; no foreign root, P4, reverse route, or cross-domain credential\n'
