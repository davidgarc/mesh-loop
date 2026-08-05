#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

for command_name in base64 helm jq kubectl rg; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running

istio_home="$(federation_istio_home)"
render_dir="$(federation_state_dir)/rendered/p4"

proxy_root_count() {
  local context="$1"
  local proxy="$2"
  "$(federation_istioctl)" --context "${context}" proxy-config secret "${proxy}" -o json 2>/dev/null | \
    jq -r '.dynamicActiveSecrets[]? | select(.name == "ROOTCA") | .secret.validationContext.trustedCa.inlineBytes' | \
    base64 --decode 2>/dev/null | rg -c -- '-----BEGIN CERTIFICATE-----'
}

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  federation_wait_for_target_conformance "${cluster}" 30 || \
    federation_die "${cluster} is not an exact conforming federation target; refusing P4 rollback"
done

# Remove foreign trust first. The empty B02 deny remains until every effective
# proxy has returned to its local-only root, avoiding an unguarded transition.
for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  domain="$(federation_cluster_domain "${cluster}")"
  context="$(federation_kind_context "${cluster}")"
  federation_log "Removing foreign public-root binding from ${cluster}"
  helm upgrade istiod "${istio_home}/manifests/charts/istio-control/istio-discovery" \
    --kube-context "${context}" --namespace istio-system \
    --values "${ROOT_DIR}/gitops/federation/domains/${domain}/mesh-config/istiod-values.yaml" \
    --values "${ROOT_DIR}/gitops/federation/platform/${cluster}/istiod-values.yaml" \
    --wait --timeout 5m >/dev/null
  kubectl --context "${context}" -n istio-system rollout status deployment/istiod --timeout=240s >/dev/null
done

converged='false'
for _ in $(seq 1 120); do
  converged='true'
  for cluster in b01-a b01-b; do
    pod="$(kubectl --context "kind-${cluster}" -n checkout get pod -l app=checkout-client -o jsonpath='{.items[0].metadata.name}')"
    [[ "$(proxy_root_count "kind-${cluster}" "${pod}.checkout" || true)" == '1' ]] || converged='false'
  done
  for cluster in b02-a b02-b; do
    pricing="$(kubectl --context "kind-${cluster}" -n pricing get pod -l app=pricing -o jsonpath='{.items[0].metadata.name}')"
    gateway="$(kubectl --context "kind-${cluster}" -n istio-system get pod -l istio=eastwestgateway -o jsonpath='{.items[0].metadata.name}')"
    [[ "$(proxy_root_count "kind-${cluster}" "${pricing}.pricing" || true)" == '1' ]] || converged='false'
    [[ "$(proxy_root_count "kind-${cluster}" "${gateway}.istio-system" || true)" == '1' ]] || converged='false'
    listener="$("$(federation_istioctl)" --context "kind-${cluster}" proxy-config listener "${pricing}.pricing" --port 15006 -o json 2>/dev/null || true)"
    grep -Fq 'spiffe://b01.mesh.local/' <<<"${listener}" && converged='false'
  done
  [[ "${converged}" == 'true' ]] && break
  sleep 2
done
[[ "${converged}" == 'true' ]] || federation_die 'P4 rollback did not converge all participating proxies to local-only trust'

# Trust removal cannot invalidate an already established mTLS connection. Ask
# only the two B01 client proxies to exit after their one-root SDS view is
# effective; kubelet restarts the native sidecar in the same Pod and closes all
# pre-rollback TLS sessions without changing application or Deployment state.
for cluster in b01-a b01-b; do
  context="kind-${cluster}"
  pod="$(kubectl --context "${context}" -n checkout get pod -l app=checkout-client -o jsonpath='{.items[0].metadata.name}')"
  restart_before="$(kubectl --context "${context}" -n checkout get pod "${pod}" -o json | \
    jq '[((.status.containerStatuses // []) + (.status.initContainerStatuses // []))[] | select(.name == "istio-proxy") | .restartCount][0] // 0')"
  federation_log "Closing pre-rollback mTLS sessions in ${cluster}/${pod}"
  kubectl --context "${context}" -n checkout exec "${pod}" -c istio-proxy -- \
    curl --silent --request POST http://127.0.0.1:15000/quitquitquit >/dev/null 2>&1 || true
  restarted='false'
  for _ in $(seq 1 60); do
    restart_after="$(kubectl --context "${context}" -n checkout get pod "${pod}" -o json | \
      jq '[((.status.containerStatuses // []) + (.status.initContainerStatuses // []))[] | select(.name == "istio-proxy") | .restartCount][0] // 0')"
    ready="$(kubectl --context "${context}" -n checkout get pod "${pod}" -o json | \
      jq -r '[.status.conditions[]? | select(.type == "Ready") | .status][0] // "False"')"
    if [[ "${restart_after}" -gt "${restart_before}" && "${ready}" == 'True' && \
          "$(proxy_root_count "${context}" "${pod}.checkout" || true)" == '1' ]]; then
      restarted='true'
      break
    fi
    sleep 2
  done
  [[ "${restarted}" == 'true' ]] || federation_die "${cluster}/${pod} did not restart into local-only trust"
done

for cluster in b02-a b02-b; do
  context="$(federation_kind_context "${cluster}")"
  kubectl --context "${context}" delete \
    -f "${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b02-authentication/pricing-default-deny.yaml" \
    --ignore-not-found >/dev/null
  kubectl --context "${context}" delete \
    -f "${ROOT_DIR}/gitops/federation/federation/b01-to-b02/public-bundles/b02-trust-b01.yaml" \
    --ignore-not-found >/dev/null
done
for cluster in b01-a b01-b; do
  kubectl --context "$(federation_kind_context "${cluster}")" delete \
    -f "${ROOT_DIR}/gitops/federation/federation/b01-to-b02/public-bundles/b01-trust-b02.yaml" \
    --ignore-not-found >/dev/null
done

if [[ -e "${render_dir}" ]]; then
  case "${render_dir}" in
    "${ROOT_DIR}/.demo/federation/rendered/p4") rm -rf -- "${render_dir}" ;;
    *) federation_die "refusing unsafe P4 rendered-state removal: ${render_dir}" ;;
  esac
fi

federation_log 'P4 rollback complete: local-only roots restored before B02 default-deny removal; P3 routes and edge networks retained'
