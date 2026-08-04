#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

fail() {
  printf 'FAIL P6 trustless route: %s\n' "$*" >&2
  exit 1
}

for command_name in base64 jq kubectl openssl rg yq; do
  federation_require_cmd "${command_name}"
done
istioctl="$(federation_istioctl)"
[[ -x "${istioctl}" ]] || fail 'pinned istioctl is absent'

root_count() {
  local cluster="$1"
  local proxy="$2"
  "${istioctl}" --context "kind-${cluster}" proxy-config secret "${proxy}" -o json | \
    jq -r '.dynamicActiveSecrets[]? | select(.name == "ROOTCA") | .secret.validationContext.trustedCa.inlineBytes' | \
    base64 --decode | rg -c -- '-----BEGIN CERTIFICATE-----'
}

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  mesh="$(kubectl --context "kind-${cluster}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  [[ "$(yq eval '.caCertificates // [] | length' - <<<"${mesh}")" == '0' ]] || \
    fail "${cluster} still has a foreign-root binding"
done

for cluster in b02-a b02-b; do
  policies="$(kubectl --context "kind-${cluster}" get authorizationpolicy -A -o json | \
    jq -r '[.items[] | .metadata.namespace + "/" + .metadata.name] | sort | join(" ")')"
  [[ "${policies}" == 'pricing-negative/pricing-negative-federation-default-deny pricing/pricing-federation-default-deny' ]] || \
    fail "${cluster} did not retain the exact secure revoked B02 policy inventory"
done

for cluster in b01-a b01-b; do
  client="$(kubectl --context "kind-${cluster}" -n checkout get pod -l app=checkout-client -o jsonpath='{.items[0].metadata.name}')"
  [[ "$(root_count "${cluster}" "${client}.checkout")" == '1' ]] || \
    fail "${cluster}/${client} does not have exactly one local root"
done
for cluster in b02-a b02-b; do
  pricing="$(kubectl --context "kind-${cluster}" -n pricing get pod -l app=pricing -o jsonpath='{.items[0].metadata.name}')"
  gateway="$(kubectl --context "kind-${cluster}" -n istio-system get pod -l istio=eastwestgateway -o jsonpath='{.items[0].metadata.name}')"
  [[ "$(root_count "${cluster}" "${pricing}.pricing")" == '1' ]] || \
    fail "${cluster}/${pricing} does not have exactly one local root"
  [[ "$(root_count "${cluster}" "${gateway}.istio-system")" == '1' ]] || \
    fail "${cluster}/${gateway} does not have exactly one local root"
done

for source in b01-a b01-b; do
  client="$(kubectl --context "kind-${source}" -n checkout get pod -l app=checkout-client -o jsonpath='{.items[0].metadata.name}')"
  for destination in b02-a b02-b; do
    host="$(federation_p3_service_host "${destination}")"
    vip="$(federation_p3_service_vip "${destination}")"
    destination_pod="$(kubectl --context "kind-${destination}" -n pricing get pod -l app=pricing -o jsonpath='{.items[0].metadata.name}')"
    before="$(kubectl --context "kind-${destination}" -n pricing logs "${destination_pod}" -c echo 2>/dev/null || true)"
    probe_id="p6-trustless-${source}-${destination}-$$-$(date +%s)"
    response="$(kubectl --context "kind-${source}" -n checkout exec "${client}" -c curl -- \
      curl --silent --show-error --max-time 20 --resolve "${host}:80:${vip}" \
      -H 'Connection: close' -H "X-Mesh-Loop-Probe-ID: ${probe_id}" \
      --write-out $'\nHTTP_CODE=%{http_code}\n' "http://${host}/" 2>&1)" || \
      fail "${source}->${destination} curl transport failed: ${response}"
    grep -Fxq 'HTTP_CODE=503' <<<"${response}" || \
      fail "${source}->${destination} did not return TLS 503: ${response}"
    source_line=''
    for _ in $(seq 1 20); do
      source_line="$(kubectl --context "kind-${source}" -n checkout logs "${client}" -c istio-proxy --since=5m 2>/dev/null | \
        grep -F "probe=${probe_id}" | tail -n 1 || true)"
      [[ -n "${source_line}" ]] && break
      sleep 1
    done
    [[ -n "${source_line}" ]] || fail "${source}->${destination} lacks probe-bound source evidence"
    grep -Fq 'code=503' <<<"${source_line}" || fail "${source}->${destination} proxy did not record 503"
    grep -Eqi 'CERTIFICATE_VERIFY_FAILED|certificate verify failed|unknown ca|TLS_error|TLS error' \
      <<<"${source_line} ${response}" || fail "${source}->${destination} 503 is not a TLS verification failure"
    after="$(kubectl --context "kind-${destination}" -n pricing logs "${destination_pod}" -c echo 2>/dev/null || true)"
    [[ "${after}" == "${before}" ]] || fail "${source}->${destination} reached the B02 application"
    printf '%s -> %s HTTP=503 reason=TLS-verification app-log=unchanged\n' "${source}" "${destination}"
  done
done

printf 'PASS P6 trustless route: exact routes retained; four fresh TLS 503s; one local root per participant; B02 policy stayed fail-closed\n'
