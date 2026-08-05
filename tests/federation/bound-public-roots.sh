#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

fail() {
  printf 'FAIL P4 bound public roots: %s\n' "$*" >&2
  exit 1
}

for command_name in awk base64 date docker jq kubectl mktemp openssl rg sort yq; do
  federation_require_cmd "${command_name}"
done
istioctl="$(federation_istioctl)"
[[ -x "${istioctl}" ]] || fail 'pinned istioctl is absent'

audit_dir="$(mktemp -d "${TMPDIR:-/tmp}/mesh-loop-p4-audit.XXXXXX")"
chmod 0700 "${audit_dir}"
cleanup_audit() {
  case "${audit_dir}" in
    "${TMPDIR:-/tmp}"/mesh-loop-p4-audit.*) rm -rf -- "${audit_dir}" ;;
  esac
}
trap cleanup_audit EXIT

normalized_fingerprint_file() {
  openssl x509 -in "$1" -noout -fingerprint -sha256 | sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]'
}

normalized_fingerprint_pem() {
  openssl x509 -noout -fingerprint -sha256 | sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]'
}

root_count() {
  local context="$1"
  local proxy="$2"
  "${istioctl}" --context "${context}" proxy-config secret "${proxy}" -o json 2>/dev/null | \
    jq -r '.dynamicActiveSecrets[]? | select(.name == "ROOTCA") | .secret.validationContext.trustedCa.inlineBytes' | \
    base64 --decode 2>/dev/null | rg -c -- '-----BEGIN CERTIFICATE-----'
}

assert_exact_root_set() {
  local cluster="$1"
  local namespace="$2"
  local pod="$3"
  local slug="$4"
  local expected="$5"
  local bundle="${audit_dir}/${slug}-public-roots.pem"
  local count
  local actual
  local cert

  "${istioctl}" --context "$(federation_kind_context "${cluster}")" \
    proxy-config secret "${pod}.${namespace}" -o json | \
    jq -r '.dynamicActiveSecrets[]? | select(.name == "ROOTCA") | .secret.validationContext.trustedCa.inlineBytes' | \
    base64 --decode >"${bundle}"
  count="$(rg -c -- '-----BEGIN CERTIFICATE-----' "${bundle}")"
  [[ "${count}" == '2' ]] || fail "${cluster}/${pod} has ${count} effective roots; expected two"
  awk '
    /-----BEGIN CERTIFICATE-----/ { n += 1 }
    n > 0 { print > (prefix n ".pem") }
  ' prefix="${audit_dir}/${slug}-root-" "${bundle}"
  actual="$({
    for cert in "${audit_dir}/${slug}"-root-*.pem; do
      normalized_fingerprint_file "${cert}"
    done
  } | sort | uniq | tr '\n' ' ')"
  [[ "${actual}" == "${expected}" ]] || fail "${cluster}/${pod} effective root fingerprints are not the exact accepted pair"
}

assert_binding() {
  local cluster="$1"
  local expected_td="$2"
  local expected_foreign_fp="$3"
  local desired_file="$4"
  local context
  local mesh_config
  local desired_td
  local desired_pem
  local live_td
  local live_pem
  local istiod_env

  context="$(federation_kind_context "${cluster}")"
  [[ -f "${desired_file}" ]] || fail "${cluster} desired P4 render is absent"
  desired_td="$(yq eval -r '.meshConfig.caCertificates[0].trustDomains | join(" ")' "${desired_file}")"
  desired_pem="$(yq eval -r '.meshConfig.caCertificates[0].pem' "${desired_file}")"
  [[ "${desired_td}" == "${expected_td}" ]] || fail "${cluster} desired trust-domain binding drifted"
  [[ "$(printf '%s\n' "${desired_pem}" | normalized_fingerprint_pem)" == "${expected_foreign_fp}" ]] || \
    fail "${cluster} desired foreign-root fingerprint drifted"

  mesh_config="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  [[ "$(yq eval '.caCertificates // [] | length' - <<<"${mesh_config}")" == '1' ]] || fail "${cluster} reconciled mesh does not have exactly one foreign-root entry"
  ! grep -Fq 'trustDomainAliases:' <<<"${mesh_config}" || fail "${cluster} contains prohibited trust-domain aliases"
  live_td="$(yq eval -r '.caCertificates[0].trustDomains | join(" ")' - <<<"${mesh_config}")"
  live_pem="$(yq eval -r '.caCertificates[0].pem' - <<<"${mesh_config}")"
  [[ "${live_td}" == "${expected_td}" ]] || fail "${cluster} reconciled trust-domain binding drifted"
  [[ "$(printf '%s\n' "${live_pem}" | normalized_fingerprint_pem)" == "${expected_foreign_fp}" ]] || \
    fail "${cluster} reconciled foreign-root fingerprint drifted"
  [[ "$(printf '%s\n' "${live_pem}" | normalized_fingerprint_pem)" == "$(printf '%s\n' "${desired_pem}" | normalized_fingerprint_pem)" ]] || \
    fail "${cluster} desired and reconciled roots differ"

  istiod_env="$(kubectl --context "${context}" -n istio-system get pod -l app=istiod -o json | \
    jq -r '[.items[].spec.containers[].env[]? | select(.name == "ISTIO_MULTIROOT_MESH") | .value] | first // ""')"
  [[ "${istiod_env}" == 'true' ]] || fail "${cluster} lost ISTIO_MULTIROOT_MESH=true"
  kubectl --context "${context}" -n istio-system rollout status deployment/istiod --timeout=1s >/dev/null || \
    fail "${cluster} Istiod is not reconciled and available"
}

assert_default_deny() {
  local cluster="$1"
  local policies
  policies="$(kubectl --context "$(federation_kind_context "${cluster}")" get authorizationpolicy -A -o json)"
  [[ "$(jq '.items | length' <<<"${policies}")" == '1' ]] || fail "${cluster} does not have exactly one authorization policy"
  jq -e '
    .items[0].metadata.namespace == "pricing" and
    .items[0].metadata.name == "pricing-federation-default-deny" and
    .items[0].metadata.labels["mesh-loop.dev/work-package"] == "p4" and
    .items[0].metadata.labels["mesh-loop.dev/owner"] == "b02" and
    .items[0].spec.action == "ALLOW" and
    .items[0].spec.selector.matchLabels == {"app":"pricing"} and
    ((.items[0].spec.rules // []) | length == 0) and
    ((.items[0].spec | keys | sort) == ["action","selector"])
  ' >/dev/null <<<"${policies}" || fail "${cluster} policy is not the exact empty-ALLOW pricing default-deny"
}

client_pod() {
  kubectl --context "$(federation_kind_context "$1")" -n checkout get pod -l app=checkout-client -o jsonpath='{.items[0].metadata.name}'
}

pricing_pod() {
  kubectl --context "$(federation_kind_context "$1")" -n pricing get pod -l app=pricing -o jsonpath='{.items[0].metadata.name}'
}

gateway_pod() {
  kubectl --context "$(federation_kind_context "$1")" -n istio-system get pod -l istio=eastwestgateway -o jsonpath='{.items[0].metadata.name}'
}

gateway_received_bytes() {
  local owner="$1"
  local gateway="$2"
  local host
  host="$(federation_p3_service_host "${owner}")"
  kubectl --context "kind-${owner}" -n istio-system exec "${gateway}" -c istio-proxy -- \
    curl --silent --show-error 'http://127.0.0.1:15000/stats?format=json' 2>/dev/null | \
    jq --arg host "${host}" '
      [.stats[]?
       | select((.name? | type) == "string")
       | select(.name | contains("istio_tcp_received_bytes_total"))
       | select(.name | contains($host))
       | .value] | add // 0
    '
}

assert_p3_route() {
  local source="$1"
  local owner="$2"
  local client="$3"
  local host
  local gateway_ip
  local cluster_json
  local endpoint_json
  local endpoint_set
  host="$(federation_p3_service_host "${owner}")"
  gateway_ip="$(federation_p3_gateway_ip "${owner}")"
  cluster_json="$("${istioctl}" --context "kind-${source}" proxy-config cluster "${client}.checkout" --fqdn "${host}" -o json)"
  grep -Fq '"name": "default"' <<<"${cluster_json}" || fail "${source}/${host} lost workload SDS"
  grep -Fq '"name": "ROOTCA"' <<<"${cluster_json}" || fail "${source}/${host} lost validation SDS"
  grep -Fq "\"sni\": \"outbound_.80_._.${host}\"" <<<"${cluster_json}" || fail "${source}/${host} SNI drifted"
  grep -Fq 'spiffe://b02.mesh.local/ns/pricing/sa/pricing' <<<"${cluster_json}" || fail "${source}/${host} SAN pin drifted"
  endpoint_json="$("${istioctl}" --context "kind-${source}" proxy-config endpoints "${client}.checkout" \
    --cluster "outbound|80||${host}" -o json)"
  endpoint_set="$(jq -r '[.[].hostStatuses[]?.address.socketAddress | "\(.address):\(.portValue)"] | unique | join(" ")' <<<"${endpoint_json}")"
  [[ "${endpoint_set}" == "${gateway_ip}:15443" ]] || fail "${source}/${host} P3 endpoint set drifted: ${endpoint_set:-empty}"
}

assert_gateway_passthrough() {
  local owner="$1"
  local gateway="$2"
  local host
  local listener
  local target
  host="$(federation_p3_service_host "${owner}")"
  listener="$("${istioctl}" --context "kind-${owner}" proxy-config listener "${gateway}.istio-system" --port 15443 -o json)"
  [[ "$(jq '[.[].listenerFilters[]? | select(.name == "envoy.filters.listener.tls_inspector")] | length' <<<"${listener}")" -ge 1 ]] || \
    fail "${owner} gateway lost tls_inspector"
  target="$(jq -r --arg sni "outbound_.80_._.${host}" \
    '[.[].filterChains[]? | select((.filterChainMatch.serverNames // []) | index($sni)) | .filters[]? | select(.name == "envoy.filters.network.tcp_proxy") | .typedConfig.cluster][0] // ""' \
    <<<"${listener}")"
  [[ "${target}" == "outbound_.80_._.${host}" ]] || fail "${owner} gateway no longer TCP-forwards exact encoded SNI"
  if grep -Eqi 'DownstreamTlsContext|downstream_tls_context|downstreamTlsContext|tlsCertificateSdsSecretConfigs|validationContextSdsSecretConfig|envoy.filters.network.http_connection_manager' <<<"${listener}"; then
    fail "${owner} gateway 15443 listener terminates or validates downstream TLS"
  fi
}

probe_default_deny() {
  local source="$1"
  local owner="$2"
  local client="$3"
  local destination="$4"
  local host
  local vip
  local gateway_ip
  local probe_id
  local before_logs
  local after_logs
  local state_before
  local state_after
  local response
  local call_status
  local source_line=''
  local destination_line=''
  local gateway
  local gateway_bytes_before
  local gateway_bytes_after

  host="$(federation_p3_service_host "${owner}")"
  vip="$(federation_p3_service_vip "${owner}")"
  gateway_ip="$(federation_p3_gateway_ip "${owner}")"
  gateway="$(gateway_pod "${owner}")"
  probe_id="p4-${source}-to-${owner}-$$-$(date +%s)"
  before_logs="$(kubectl --context "kind-${owner}" -n pricing logs "${destination}" -c echo 2>/dev/null || true)"
  state_before="$(kubectl --context "kind-${owner}" -n pricing get pod "${destination}" -o json | \
    jq -r '.metadata.uid + ":" + (([.status.containerStatuses[]? | select(.name == "echo") | .restartCount][0] // 0) | tostring)')"
  gateway_bytes_before="$(gateway_received_bytes "${owner}" "${gateway}")"
  set +e
  response="$(kubectl --context "kind-${source}" -n checkout exec "${client}" -c curl -- \
    curl --silent --show-error --max-time 20 --resolve "${host}:80:${vip}" \
    -H 'Connection: close' -H "X-Mesh-Loop-Probe-ID: ${probe_id}" \
    --write-out $'\nHTTP_CODE=%{http_code}\n' "http://${host}/" 2>&1)"
  call_status=$?
  set -e
  [[ "${call_status}" == '0' ]] || fail "${source}->${host} curl transport failed: ${response}"
  [[ "$(grep -c '^HTTP_CODE=403$' <<<"${response}")" == '1' ]] || fail "${source}->${host} did not return exact 403: ${response}"
  grep -Fq 'RBAC: access denied' <<<"${response}" || fail "${source}->${host} 403 was not an RBAC denial"
  ! grep -Eq '"cluster":"b02-[ab]"' <<<"${response}" || fail "${source}->${host} returned a B02 application marker"

  for _ in $(seq 1 20); do
    source_line="$(kubectl --context "kind-${source}" -n checkout logs "${client}" -c istio-proxy --since=5m 2>/dev/null | \
      grep -F "probe=${probe_id}" | tail -n 1 || true)"
    destination_line="$(kubectl --context "kind-${owner}" -n pricing logs "${destination}" -c istio-proxy --since=5m 2>/dev/null | \
      grep -F "probe=${probe_id}" | tail -n 1 || true)"
    [[ -n "${source_line}" && -n "${destination_line}" ]] && break
    sleep 1
  done
  [[ -n "${source_line}" ]] || fail "${source}->${host} lacks probe-bound source-sidecar evidence"
  [[ -n "${destination_line}" ]] || fail "${source}->${host} lacks probe-bound B02 pricing-sidecar evidence"
  grep -Fq 'code=403' <<<"${source_line}" || fail "${source}->${host} source sidecar did not record 403"
  grep -Fq "upstream=${gateway_ip}:15443" <<<"${source_line}" || fail "${source}->${host} source did not select the declared P3 gateway"
  grep -Fq 'code=403' <<<"${destination_line}" || fail "${source}->${host} B02 sidecar did not generate 403"
  grep -Fq 'rbac_access_denied' <<<"${destination_line}" || fail "${source}->${host} B02 denial is not effective RBAC default-deny"
  grep -Fq 'downstream_peer=spiffe://b01.mesh.local/ns/checkout/sa/checkout' <<<"${destination_line}" || \
    fail "${source}->${host} B02 sidecar did not authenticate the original exact B01 workload principal"

  gateway_bytes_after="${gateway_bytes_before}"
  for _ in $(seq 1 20); do
    gateway_bytes_after="$(gateway_received_bytes "${owner}" "${gateway}")"
    [[ "${gateway_bytes_after}" -gt "${gateway_bytes_before}" ]] && break
    sleep 1
  done
  [[ "${gateway_bytes_after}" -gt "${gateway_bytes_before}" ]] || \
    fail "${source}->${host} did not increase the exact gateway destination byte counter"

  after_logs="$(kubectl --context "kind-${owner}" -n pricing logs "${destination}" -c echo 2>/dev/null || true)"
  state_after="$(kubectl --context "kind-${owner}" -n pricing get pod "${destination}" -o json | \
    jq -r '.metadata.uid + ":" + (([.status.containerStatuses[]? | select(.name == "echo") | .restartCount][0] // 0) | tostring)')"
  [[ "${after_logs}" == "${before_logs}" ]] || fail "${source}->${host} reached the B02 application"
  [[ "${state_after}" == "${state_before}" ]] || fail "${source}->${host} destination Pod UID or app restart count changed"
  printf '%s -> %s HTTP=403 peer=%s app-log=unchanged\n' \
    "${source}" "${host}" 'spiffe://b01.mesh.local/ns/checkout/sa/checkout'
}

b01_root="$(federation_state_dir)/pki/b01/root-cert.pem"
b02_root="$(federation_state_dir)/pki/b02/root-cert.pem"
[[ -s "${b01_root}" && -s "${b02_root}" ]] || fail 'accepted public roots are absent'
b01_fp="$(normalized_fingerprint_file "${b01_root}")"
b02_fp="$(normalized_fingerprint_file "${b02_root}")"
[[ "${b01_fp}" != "${b02_fp}" ]] || fail 'B01 and B02 roots are not distinct'
expected_root_set="$(printf '%s\n%s\n' "${b01_fp}" "${b02_fp}" | sort | tr '\n' ' ')"

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  federation_wait_for_target_conformance "${cluster}" 30 || fail "${cluster} is not an exact conforming target"
  context="kind-${cluster}"
  peer="$(federation_cluster_peer "${cluster}")"
  remote_names="$(kubectl --context "${context}" -n istio-system get secrets -l 'istio/multiCluster=true' -o json | jq -r '[.items[].metadata.name] | sort | join(" ")')"
  [[ "${remote_names}" == "istio-remote-secret-${peer}" ]] || fail "${cluster} cross-domain discovery credential boundary drifted"
done

render_dir="$(federation_state_dir)/rendered/p4"
for cluster in b01-a b01-b; do
  assert_binding "${cluster}" "${FEDERATION_B02_TRUST_DOMAIN}" "${b02_fp}" "${render_dir}/b01-trust-b02.yaml"
done
for cluster in b02-a b02-b; do
  assert_binding "${cluster}" "${FEDERATION_B01_TRUST_DOMAIN}" "${b01_fp}" "${render_dir}/b02-trust-b01.yaml"
  assert_default_deny "${cluster}"
done
for cluster in b01-a b01-b; do
  [[ "$(kubectl --context "kind-${cluster}" get authorizationpolicy -A -o json | jq '.items | length')" == '0' ]] || \
    fail "${cluster} contains authorization outside B02 ownership"
done
[[ -z "$(kubectl --context kind-mgmt get namespace istio-system --ignore-not-found -o name)" ]] || \
  fail 'mgmt unexpectedly contains Istio or authorization state'

client_a="$(client_pod b01-a)"
client_b="$(client_pod b01-b)"
pricing_a="$(pricing_pod b02-a)"
pricing_b="$(pricing_pod b02-b)"
gateway_a="$(gateway_pod b02-a)"
gateway_b="$(gateway_pod b02-b)"

effective='false'
for _ in $(seq 1 120); do
  if [[ "$(root_count kind-b01-a "${client_a}.checkout" || true)" == '2' && \
        "$(root_count kind-b01-b "${client_b}.checkout" || true)" == '2' && \
        "$(root_count kind-b02-a "${pricing_a}.pricing" || true)" == '2' && \
        "$(root_count kind-b02-b "${pricing_b}.pricing" || true)" == '2' && \
        "$(root_count kind-b02-a "${gateway_a}.istio-system" || true)" == '2' && \
        "$(root_count kind-b02-b "${gateway_b}.istio-system" || true)" == '2' ]]; then
    listener_a="$("${istioctl}" --context kind-b02-a proxy-config listener "${pricing_a}.pricing" --port 15006 -o json 2>/dev/null || true)"
    listener_b="$("${istioctl}" --context kind-b02-b proxy-config listener "${pricing_b}.pricing" --port 15006 -o json 2>/dev/null || true)"
    if grep -Fq 'spiffe://b01.mesh.local/' <<<"${listener_a}" && grep -Fq 'spiffe://b01.mesh.local/' <<<"${listener_b}"; then
      effective='true'
      break
    fi
  fi
  sleep 2
done
[[ "${effective}" == 'true' ]] || fail 'bound roots did not become effective in all six proxies and both B02 inbound listeners'

assert_exact_root_set b01-a checkout "${client_a}" b01-a-client "${expected_root_set}"
assert_exact_root_set b01-b checkout "${client_b}" b01-b-client "${expected_root_set}"
assert_exact_root_set b02-a pricing "${pricing_a}" b02-a-pricing "${expected_root_set}"
assert_exact_root_set b02-b pricing "${pricing_b}" b02-b-pricing "${expected_root_set}"
assert_exact_root_set b02-a istio-system "${gateway_a}" b02-a-gateway "${expected_root_set}"
assert_exact_root_set b02-b istio-system "${gateway_b}" b02-b-gateway "${expected_root_set}"

for listener in "${listener_a}" "${listener_b}"; do
  grep -Fq 'spiffe://b02.mesh.local/' <<<"${listener}" || fail 'B02 listener lost its local trust-domain matcher'
  ! grep -Fq 'spiffe://b01.mesh.local/ns/checkout/sa/checkout' <<<"${listener}" || fail 'P5 exact principal appeared in B02 listener'
done

for owner in b02-a b02-b; do
  if [[ "${owner}" == 'b02-a' ]]; then gateway="${gateway_a}"; else gateway="${gateway_b}"; fi
  assert_gateway_passthrough "${owner}" "${gateway}"
done
for source in b01-a b01-b; do
  if [[ "${source}" == 'b01-a' ]]; then client="${client_a}"; else client="${client_b}"; fi
  for owner in b02-a b02-b; do
    assert_p3_route "${source}" "${owner}" "${client}"
    if [[ "${owner}" == 'b02-a' ]]; then destination="${pricing_a}"; else destination="${pricing_b}"; fi
    probe_default_deny "${source}" "${owner}" "${client}" "${destination}"
  done
done

[[ "$(kubectl --context kind-mgmt get secrets -A -l 'istio/multiCluster=true' -o json | jq '.items | length')" == '0' ]] || \
  fail 'mgmt contains a mesh-discovery credential'

printf 'PASS P4 bound public roots: exact bilateral bindings and two-root SDS; four B02-sidecar 403s with original B01 peer; apps untouched; P3 route/pass-through preserved; no exact grant or reverse credential\n'
