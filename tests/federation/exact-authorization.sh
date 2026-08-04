#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

fail() { printf 'FAIL P5 exact authorization: %s\n' "$*" >&2; exit 1; }
for command_name in base64 date docker jq kubectl mktemp openssl rg; do federation_require_cmd "${command_name}"; done
istioctl="$(federation_istioctl)"
[[ -x "${istioctl}" ]] || fail 'pinned istioctl is absent'
expectation="${P5_EXPECTATION:-}"
case "${expectation}" in fixtures | grant | revoked) ;; *) fail 'set P5_EXPECTATION to fixtures, grant, or revoked' ;; esac
phase="${P5_EVIDENCE_PHASE:-unspecified}"
convergence_started="${P5_RECONCILE_STARTED_EPOCH:-$(date +%s)}"
[[ "${convergence_started}" =~ ^[0-9]+$ ]] || fail 'P5_RECONCILE_STARTED_EPOCH must be a Unix epoch integer'
principal='spiffe://b01.mesh.local/ns/checkout/sa/checkout'
policy_principal='b01.mesh.local/ns/checkout/sa/checkout'
sibling_principal='spiffe://b01.mesh.local/ns/checkout/sa/checkout-sibling'
wrong_principal='spiffe://b01.mesh.local/ns/checkout-wrong/sa/checkout-wrong'
negative_san='spiffe://b02.mesh.local/ns/pricing-negative/sa/pricing-negative'
audit_dir="$(mktemp -d "${TMPDIR:-/tmp}/mesh-loop-p5-audit.XXXXXX")"
trap 'case "${audit_dir}" in "${TMPDIR:-/tmp}"/mesh-loop-p5-audit.*) rm -rf -- "${audit_dir}" ;; esac' EXIT

pod_for() {
  local cluster="$1" namespace="$2" label="$3"
  kubectl --context "kind-${cluster}" -n "${namespace}" get pod -l "${label}" -o jsonpath='{.items[0].metadata.name}'
}

assert_leaf_uri() {
  local cluster="$1" namespace="$2" pod="$3" expected="$4" slug="$5"
  local cert="${audit_dir}/${slug}.pem"
  "${istioctl}" --context "kind-${cluster}" proxy-config secret "${pod}.${namespace}" -o json | \
    jq -r '.dynamicActiveSecrets[]? | select(.name == "default") | .secret.tlsCertificate.certificateChain.inlineBytes' | \
    base64 --decode >"${cert}"
  [[ -s "${cert}" ]] || fail "${cluster}/${namespace}/${pod} leaf certificate is absent"
  uris="$(openssl x509 -in "${cert}" -noout -ext subjectAltName | rg -o 'URI:[^,[:space:]]+' | sed 's/^URI://' | sort -u | tr '\n' ' ')"
  [[ "${uris}" == "${expected} " ]] || fail "${cluster}/${namespace}/${pod} URI SAN is ${uris:-empty}, expected ${expected}"
}

normalized_fingerprint_file() {
  openssl x509 -in "$1" -noout -fingerprint -sha256 | sed 's/^[^=]*=//' | tr -d ':' | tr '[:lower:]' '[:upper:]'
}

expected_root_set_for_cluster() {
  case "$1" in
    b01-a) printf '%s\n' "${P5_EXPECTED_ROOT_SET_B01_A:-${expected_root_set}}" ;;
    b01-b) printf '%s\n' "${P5_EXPECTED_ROOT_SET_B01_B:-${expected_root_set}}" ;;
    b02-a) printf '%s\n' "${P5_EXPECTED_ROOT_SET_B02_A:-${expected_root_set}}" ;;
    b02-b) printf '%s\n' "${P5_EXPECTED_ROOT_SET_B02_B:-${expected_root_set}}" ;;
    *) fail "unknown root-set cluster $1" ;;
  esac
}

assert_exact_roots() {
  local cluster="$1" namespace="$2" pod="$3" slug="$4"
  local bundle="${audit_dir}/${slug}-roots.pem"
  local cluster_expected
  local expected_count
  "${istioctl}" --context "kind-${cluster}" proxy-config secret "${pod}.${namespace}" -o json | \
    jq -r '.dynamicActiveSecrets[]? | select(.name == "ROOTCA") | .secret.validationContext.trustedCa.inlineBytes' | \
    base64 --decode >"${bundle}"
  cluster_expected="$(expected_root_set_for_cluster "${cluster}")"
  [[ "${cluster_expected}" =~ ^([0-9A-F]{64}[[:space:]])*[0-9A-F]{64}[[:space:]]$ ]] || \
    fail "${cluster} expected root set has an invalid fingerprint contract"
  expected_count="$(wc -w <<<"${cluster_expected}" | tr -d ' ')"
  [[ "$(rg -c -- '-----BEGIN CERTIFICATE-----' "${bundle}")" == "${expected_count}" ]] || \
    fail "${cluster}/${namespace}/${pod} does not have exactly ${expected_count} roots"
  awk '/-----BEGIN CERTIFICATE-----/ {n += 1} n > 0 {print > (prefix n ".pem")}' prefix="${audit_dir}/${slug}-root-" "${bundle}"
  actual="$({ for cert in "${audit_dir}/${slug}"-root-*.pem; do normalized_fingerprint_file "${cert}"; done; } | sort -u | tr '\n' ' ')"
  [[ "${actual}" == "${cluster_expected}" ]] || fail "${cluster}/${namespace}/${pod} root fingerprint set drifted"
}

route_values() {
  case "$1" in
    pricing:b02-a) printf '%s\n' 'pricing-b02-a.pricing.svc.cluster.local|240.20.0.1|10.216.255.200|spiffe://b02.mesh.local/ns/pricing/sa/pricing|pricing' ;;
    pricing:b02-b) printf '%s\n' 'pricing-b02-b.pricing.svc.cluster.local|240.20.0.2|10.217.255.200|spiffe://b02.mesh.local/ns/pricing/sa/pricing|pricing' ;;
    negative:b02-a) printf '%s\n' 'pricing-negative-b02-a.pricing-negative.svc.cluster.local|240.20.0.3|10.216.255.200|spiffe://b02.mesh.local/ns/pricing-negative/sa/pricing-negative|pricing-negative' ;;
    negative:b02-b) printf '%s\n' 'pricing-negative-b02-b.pricing-negative.svc.cluster.local|240.20.0.4|10.217.255.200|spiffe://b02.mesh.local/ns/pricing-negative/sa/pricing-negative|pricing-negative' ;;
    *) fail "unknown route $1" ;;
  esac
}

assert_route() {
  local source="$1" namespace="$2" pod="$3" kind="$4" owner="$5"
  IFS='|' read -r host _ gateway san _ <<<"$(route_values "${kind}:${owner}")"
  cluster_json="$("${istioctl}" --context "kind-${source}" proxy-config cluster "${pod}.${namespace}" --fqdn "${host}" -o json)"
  grep -Fq '"name": "default"' <<<"${cluster_json}" || fail "${source}/${namespace}/${host} lost workload SDS"
  grep -Fq '"name": "ROOTCA"' <<<"${cluster_json}" || fail "${source}/${namespace}/${host} lost validation SDS"
  grep -Fq "\"sni\": \"outbound_.80_._.${host}\"" <<<"${cluster_json}" || fail "${source}/${namespace}/${host} SNI drifted"
  grep -Fq "${san}" <<<"${cluster_json}" || fail "${source}/${namespace}/${host} SAN pin drifted"
  endpoints="$("${istioctl}" --context "kind-${source}" proxy-config endpoints "${pod}.${namespace}" --cluster "outbound|80||${host}" -o json)"
  set="$(jq -r '[.[].hostStatuses[]?.address.socketAddress | "\(.address):\(.portValue)"] | unique | join(" ")' <<<"${endpoints}")"
  [[ "${set}" == "${gateway}:15443" ]] || fail "${source}/${namespace}/${host} endpoint set drifted: ${set:-empty}"
}

assert_gateway() {
  local owner="$1" gateway="$2"
  listener="$("${istioctl}" --context "kind-${owner}" proxy-config listener "${gateway}.istio-system" --port 15443 -o json)"
  [[ "$(jq '[.[].listenerFilters[]? | select(.name == "envoy.filters.listener.tls_inspector")] | length' <<<"${listener}")" -ge 1 ]] || fail "${owner} gateway lost TLS inspection"
  for kind in pricing negative; do
    IFS='|' read -r host _ _ _ _ <<<"$(route_values "${kind}:${owner}")"
    target="$(jq -r --arg sni "outbound_.80_._.${host}" '[.[].filterChains[]? | select((.filterChainMatch.serverNames // []) | index($sni)) | .filters[]? | select(.name == "envoy.filters.network.tcp_proxy") | .typedConfig.cluster][0] // ""' <<<"${listener}")"
    [[ "${target}" == "outbound_.80_._.${host}" ]] || fail "${owner} gateway does not pass through ${host}"
  done
  ! grep -Eqi 'DownstreamTlsContext|downstream_tls_context|downstreamTlsContext|http_connection_manager' <<<"${listener}" || fail "${owner} gateway terminates TLS or HTTP"
}

gateway_received_bytes() {
  local owner="$1" gateway="$2" host="$3"
  kubectl --context "kind-${owner}" -n istio-system exec "${gateway}" -c istio-proxy -- \
    curl --silent --show-error 'http://127.0.0.1:15000/stats?format=json' 2>/dev/null | \
    jq --arg host "${host}" '[.stats[]? | select((.name? | type) == "string") | select(.name | contains("istio_tcp_received_bytes_total")) | select(.name | contains($host)) | .value] | add // 0'
}

probe() {
  local source="$1" caller_ns="$2" caller="$3" owner="$4" kind="$5" expected_code="$6" expected_peer="$7"
  IFS='|' read -r host vip gateway _ app <<<"$(route_values "${kind}:${owner}")"
  dest_ns="${app}"
  dest="$(pod_for "${owner}" "${dest_ns}" "app=${app}")"
  gateway_pod="$(pod_for "${owner}" istio-system istio=eastwestgateway)"
  probe_id="p5-${phase}-${expectation}-${source}-${caller_ns}-${owner}-${kind}-$$-${RANDOM}"
  before_logs="$(kubectl --context "kind-${owner}" -n "${dest_ns}" logs "${dest}" -c echo 2>/dev/null || true)"
  state_before="$(kubectl --context "kind-${owner}" -n "${dest_ns}" get pod "${dest}" -o json | jq -r '.metadata.uid + ":" + (([.status.containerStatuses[]? | select(.name == "echo") | .restartCount][0] // 0) | tostring)')"
  gateway_before="$(gateway_received_bytes "${owner}" "${gateway_pod}" "${host}")"
  set +e
  response="$(kubectl --context "kind-${source}" -n "${caller_ns}" exec "${caller}" -c curl -- curl --silent --show-error --max-time 20 --resolve "${host}:80:${vip}" -H 'Connection: close' -H "X-Mesh-Loop-Probe-ID: ${probe_id}" --write-out $'\nHTTP_CODE=%{http_code}\n' "http://${host}/" 2>&1)"
  status=$?
  set -e
  [[ "${status}" == '0' ]] || fail "${source}/${caller_ns}->${host} transport failed: ${response}"
  [[ "$(grep -c "^HTTP_CODE=${expected_code}$" <<<"${response}")" == '1' ]] || fail "${source}/${caller_ns}->${host} expected ${expected_code}: ${response}"
  source_line=''; destination_line=''
  for _ in $(seq 1 20); do
    source_line="$(kubectl --context "kind-${source}" -n "${caller_ns}" logs "${caller}" -c istio-proxy --since=5m 2>/dev/null | grep -F "probe=${probe_id}" | tail -n 1 || true)"
    destination_line="$(kubectl --context "kind-${owner}" -n "${dest_ns}" logs "${dest}" -c istio-proxy --since=5m 2>/dev/null | grep -F "probe=${probe_id}" | tail -n 1 || true)"
    [[ -n "${source_line}" && -n "${destination_line}" ]] && break
    sleep 1
  done
  [[ -n "${source_line}" && -n "${destination_line}" ]] || fail "${source}/${caller_ns}->${host} lacks probe-bound sidecar logs"
  grep -Fq "code=${expected_code}" <<<"${source_line}" || fail "${source}/${caller_ns}->${host} source code mismatch"
  grep -Fq "upstream=${gateway}:15443" <<<"${source_line}" || fail "${source}/${caller_ns}->${host} bypassed exact gateway"
  grep -Fq "code=${expected_code}" <<<"${destination_line}" || fail "${source}/${caller_ns}->${host} destination code mismatch"
  grep -Fq "downstream_peer=${expected_peer}" <<<"${destination_line}" || fail "${source}/${caller_ns}->${host} original peer mismatch"
  gateway_after="${gateway_before}"
  for _ in $(seq 1 20); do
    gateway_after="$(gateway_received_bytes "${owner}" "${gateway_pod}" "${host}")"
    [[ "${gateway_after}" -gt "${gateway_before}" ]] && break
    sleep 1
  done
  [[ "${gateway_after}" -gt "${gateway_before}" ]] || fail "${source}/${caller_ns}->${host} did not increment exact gateway bytes"
  after_logs="$(kubectl --context "kind-${owner}" -n "${dest_ns}" logs "${dest}" -c echo 2>/dev/null || true)"
  state_after="$(kubectl --context "kind-${owner}" -n "${dest_ns}" get pod "${dest}" -o json | jq -r '.metadata.uid + ":" + (([.status.containerStatuses[]? | select(.name == "echo") | .restartCount][0] // 0) | tostring)')"
  [[ "${state_after}" == "${state_before}" ]] || fail "${source}/${caller_ns}->${host} changed destination UID/restart state"
  if [[ "${expected_code}" == '200' ]]; then
    grep -Fq "\"cluster\":\"${owner}\"" <<<"${response}" || fail "${source}/${caller_ns}->${host} lacks selected destination marker"
    grep -Fq "\"service\":\"${app}\"" <<<"${response}" || fail "${source}/${caller_ns}->${host} wrong application marker"
    [[ "${after_logs}" != "${before_logs}" ]] || fail "${source}/${caller_ns}->${host} did not cross the application boundary"
  else
    grep -Fq 'RBAC: access denied' <<<"${response}" || fail "${source}/${caller_ns}->${host} denial is not RBAC"
    grep -Fq 'rbac_access_denied' <<<"${destination_line}" || fail "${source}/${caller_ns}->${host} denial was not generated by destination RBAC"
    [[ "${after_logs}" == "${before_logs}" ]] || fail "${source}/${caller_ns}->${host} crossed the denied application boundary"
  fi
  printf '%s/%s -> %s HTTP=%s peer=%s\n' "${source}" "${caller_ns}" "${host}" "${expected_code}" "${expected_peer}"
}

probe_reverse_absent() {
  local owner="$1" target="$2"
  local client host before after state_before state_after response status probe_id source_line
  client="$(pod_for "${owner}" pricing app=pricing-client)"
  host="checkout-${target}.checkout.svc.cluster.local"
  target_pod="$(pod_for "${target}" checkout app=checkout)"
  before="$(kubectl --context "kind-${target}" -n checkout logs "${target_pod}" -c echo 2>/dev/null || true)"
  state_before="$(kubectl --context "kind-${target}" -n checkout get pod "${target_pod}" -o json | jq -r '.metadata.uid + ":" + (([.status.containerStatuses[]? | select(.name == "echo") | .restartCount][0] // 0) | tostring)')"
  probe_id="p5-${phase}-reverse-${owner}-${target}-$$-${RANDOM}"
  set +e
  response="$(kubectl --context "kind-${owner}" -n pricing exec "${client}" -c curl -- curl --silent --show-error --connect-timeout 3 --max-time 8 --resolve "${host}:80:240.10.0.1" -H 'Connection: close' -H "X-Mesh-Loop-Probe-ID: ${probe_id}" --write-out $'\nHTTP_CODE=%{http_code}\n' "http://${host}/" 2>&1)"
  status=$?
  set -e
  ! grep -Fq 'HTTP_CODE=200' <<<"${response}" || fail "${owner}->${host} unexpectedly had a reverse success route"
  ! grep -Fq '"domain":"B01"' <<<"${response}" || fail "${owner}->${host} returned a B01 application marker"
  source_line=''
  for _ in $(seq 1 20); do
    source_line="$(kubectl --context "kind-${owner}" -n pricing logs "${client}" -c istio-proxy --since=5m 2>/dev/null | grep -F "probe=${probe_id}" | tail -n 1 || true)"
    [[ "${status}" != '0' || -n "${source_line}" ]] && break
    sleep 1
  done
  if [[ "${status}" == '0' ]]; then
    [[ -n "${source_line}" ]] || fail "${owner}->${host} reverse rejection lacks source-sidecar evidence"
    ! grep -Fq 'code=200' <<<"${source_line}" || fail "${owner}->${host} reverse source sidecar recorded 200"
  fi
  after="$(kubectl --context "kind-${target}" -n checkout logs "${target_pod}" -c echo 2>/dev/null || true)"
  state_after="$(kubectl --context "kind-${target}" -n checkout get pod "${target_pod}" -o json | jq -r '.metadata.uid + ":" + (([.status.containerStatuses[]? | select(.name == "echo") | .restartCount][0] // 0) | tostring)')"
  [[ "${after}" == "${before}" && "${state_after}" == "${state_before}" ]] || fail "${owner}->${host} crossed the reverse application boundary"
  printf '%s/pricing -> %s reverse=unroutable-or-denied status=%s\n' "${owner}" "${host}" "${status}"
}

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  federation_wait_for_target_conformance "${cluster}" 30 || fail "${cluster} is not an exact conforming target"
  peer="$(federation_cluster_peer "${cluster}")"
  names="$(kubectl --context "kind-${cluster}" -n istio-system get secrets -l 'istio/multiCluster=true' -o json | jq -r '[.items[].metadata.name] | sort | join(" ")')"
  [[ "${names}" == "istio-remote-secret-${peer}" ]] || fail "${cluster} credential graph drifted"
  mesh="$(kubectl --context "kind-${cluster}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  ! grep -Fq 'trustDomainAliases:' <<<"${mesh}" || fail "${cluster} contains a trust-domain alias"
done
b01_root="$(federation_state_dir)/pki/b01/root-cert.pem"
b02_root="$(federation_state_dir)/pki/b02/root-cert.pem"
[[ -s "${b01_root}" && -s "${b02_root}" ]] || fail 'accepted public roots are absent'
expected_root_set="$(printf '%s\n%s\n' "$(normalized_fingerprint_file "${b01_root}")" "$(normalized_fingerprint_file "${b02_root}")" | sort -u | tr '\n' ' ')"
[[ "$(wc -w <<<"${expected_root_set}" | tr -d ' ')" == '2' ]] || fail 'accepted B01/B02 roots are not distinct'
for source in b01-a b01-b; do
  [[ "$(kubectl --context "kind-${source}" get authorizationpolicy -A -o json | jq '.items | length')" == '0' ]] || fail "${source} contains non-B02 authorization"
done
for owner in b02-a b02-b; do
  names="$(kubectl --context "kind-${owner}" get authorizationpolicy -A -o json | jq -r '[.items[] | .metadata.namespace + "/" + .metadata.name] | sort | join(" ")')"
  expected_names='pricing-negative/pricing-negative-federation-default-deny pricing/pricing-federation-default-deny'
  [[ "${expectation}" == 'grant' ]] && expected_names='pricing-negative/pricing-negative-federation-default-deny pricing/pricing-allow-exact-b01-checkout pricing/pricing-federation-default-deny'
  [[ "${names}" == "${expected_names}" ]] || fail "${owner} policy inventory drifted: ${names:-none}"
  if [[ "${expectation}" == 'grant' ]]; then
    grant_json="$(kubectl --context "kind-${owner}" -n pricing get authorizationpolicy pricing-allow-exact-b01-checkout -o json)"
    jq -e --arg p "${policy_principal}" '.spec.action == "ALLOW" and .spec.selector.matchLabels == {"app":"pricing"} and .spec.rules == [{"from":[{"source":{"principals":[$p]}}]}]' >/dev/null <<<"${grant_json}" || fail "${owner} grant is not exact"
  fi
done

for source in b01-a b01-b; do
  canonical="$(pod_for "${source}" checkout app=checkout-client)"
  sibling="$(pod_for "${source}" checkout app=checkout-sibling-client)"
  wrong="$(pod_for "${source}" checkout-wrong app=checkout-wrong-client)"
  assert_leaf_uri "${source}" checkout "${canonical}" "${principal}" "${source}-canonical"
  assert_leaf_uri "${source}" checkout "${sibling}" "${sibling_principal}" "${source}-sibling"
  assert_leaf_uri "${source}" checkout-wrong "${wrong}" "${wrong_principal}" "${source}-wrong"
  assert_exact_roots "${source}" checkout "${canonical}" "${source}-canonical"
  assert_exact_roots "${source}" checkout "${sibling}" "${source}-sibling"
  assert_exact_roots "${source}" checkout-wrong "${wrong}" "${source}-wrong"
  for owner in b02-a b02-b; do
    assert_route "${source}" checkout "${canonical}" pricing "${owner}"
    assert_route "${source}" checkout "${canonical}" negative "${owner}"
    assert_route "${source}" checkout-wrong "${wrong}" pricing "${owner}"
  done
done
for owner in b02-a b02-b; do
  dest="$(pod_for "${owner}" pricing-negative app=pricing-negative)"
  assert_leaf_uri "${owner}" pricing-negative "${dest}" "${negative_san}" "${owner}-negative"
  gateway="$(pod_for "${owner}" istio-system istio=eastwestgateway)"
  pricing="$(pod_for "${owner}" pricing app=pricing)"
  pricing_client="$(pod_for "${owner}" pricing app=pricing-client)"
  assert_exact_roots "${owner}" pricing "${pricing}" "${owner}-pricing"
  assert_exact_roots "${owner}" pricing "${pricing_client}" "${owner}-pricing-client"
  assert_exact_roots "${owner}" pricing-negative "${dest}" "${owner}-negative"
  assert_exact_roots "${owner}" istio-system "${gateway}" "${owner}-gateway"
  assert_gateway "${owner}" "${gateway}"
  converged='false'
  for attempt in $(seq 1 120); do
    listener="$("${istioctl}" --context "kind-${owner}" proxy-config listener "${pricing}.pricing" --port 15006 -o json 2>/dev/null || true)"
    if [[ "${expectation}" == 'grant' ]] && grep -Fq "${principal}" <<<"${listener}"; then converged='true'; break; fi
    if [[ "${expectation}" != 'grant' ]] && [[ -n "${listener}" ]] && ! grep -Fq "${principal}" <<<"${listener}"; then converged='true'; break; fi
    sleep 2
  done
  elapsed=$(( $(date +%s) - convergence_started ))
  [[ "${converged}" == 'true' ]] || fail "${owner} effective listener remained stale after ${attempt} polls/${elapsed}s"
  ! grep -Fq "${sibling_principal}" <<<"${listener}" || fail "${owner} listener broadened to sibling identity"
  ! grep -Fq "${wrong_principal}" <<<"${listener}" || fail "${owner} listener broadened to wrong namespace/SA"
  printf '%s effective-listener=%s polls=%s elapsed=%ss\n' "${owner}" "${expectation}" "${attempt}" "${elapsed}"
done

for owner in b02-a b02-b; do
  service_entries="$(kubectl --context "kind-${owner}" get serviceentry -A -o json | jq -r '[.items[].spec.hosts[]?] | join(" ")')"
  ! grep -Eq 'checkout(-b01-[ab])?\.checkout\.svc\.cluster\.local' <<<"${service_entries}" || fail "${owner} contains a reverse B01 ServiceEntry"
  for target in b01-a b01-b; do probe_reverse_absent "${owner}" "${target}"; done
done

for source in b01-a b01-b; do
  canonical="$(pod_for "${source}" checkout app=checkout-client)"
  sibling="$(pod_for "${source}" checkout app=checkout-sibling-client)"
  wrong="$(pod_for "${source}" checkout-wrong app=checkout-wrong-client)"
  for owner in b02-a b02-b; do
    canonical_code=403; [[ "${expectation}" == grant ]] && canonical_code=200
    probe "${source}" checkout "${canonical}" "${owner}" pricing "${canonical_code}" "${principal}"
    probe "${source}" checkout "${sibling}" "${owner}" pricing 403 "${sibling_principal}"
    probe "${source}" checkout-wrong "${wrong}" "${owner}" pricing 403 "${wrong_principal}"
    probe "${source}" checkout "${canonical}" "${owner}" negative 403 "${principal}"
  done
done
[[ "$(kubectl --context kind-mgmt get secrets -A -l 'istio/multiCluster=true' -o json | jq '.items | length')" == '0' ]] || fail 'mgmt contains a mesh-discovery credential'
printf 'PASS P5 %s/%s: exact grant state, four canonical paths, sibling and wrong-identity denials, negative destination, leaf SANs, pass-through, original peer, and app boundaries\n' "${phase}" "${expectation}"
