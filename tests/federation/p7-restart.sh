#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"
# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=../../infra/bootstrap/federation/gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

fail() { printf 'FAIL P7 restart: %s\n' "$*" >&2; exit 1; }

for command_name in docker git jq kubectl openssl; do
  federation_require_cmd "${command_name}"
done

rotation_id="${P7_ROTATION_ID:-}"
runtime_revision="${P7_RUNTIME_REVISION:-}"
source_revision="${P7_SOURCE_REVISION:-$(git rev-parse HEAD)}"
authz_expectation="${FEDERATION_P7_AUTHZ_EXPECTATION:-revoked}"
rotation_dir="$(federation_state_dir)/pki/rotations/b01/${rotation_id}"
ttl_dir="$(federation_state_dir)/p7/rehearsal-ttl/${rotation_id}"
old_root="$(federation_state_dir)/pki/b01/root-cert.pem"
new_root="${rotation_dir}/root-cert.pem"
restart_order=(b01-a b01-b)
stopped_cluster=''

[[ "${rotation_id}" =~ ^[a-z0-9][a-z0-9._-]{2,63}$ ]] || fail 'P7_ROTATION_ID is not a bounded immutable ID'
[[ "${runtime_revision}" =~ ^[0-9a-f]{40}$ ]] || fail 'P7_RUNTIME_REVISION is not an immutable Git SHA'
[[ "${source_revision}" =~ ^[0-9a-f]{40}$ ]] || fail 'P7_SOURCE_REVISION is not an immutable Git SHA'
[[ "${source_revision}" == "$(git rev-parse HEAD)" ]] || fail 'P7_SOURCE_REVISION does not equal the checked-out source revision'
[[ -z "$(git status --short)" ]] || fail 'source worktree is not clean'
[[ "${authz_expectation}" == revoked ]] || fail 'restart proof requires the secure revoked authorization posture'
[[ -f "${rotation_dir}/stage" && ! -L "${rotation_dir}/stage" ]] || fail 'rotation stage is absent or a symlink'
[[ "$(<"${rotation_dir}/stage")" == retired ]] || fail 'B01 old root is not retired'
[[ -f "${ttl_dir}/status" && ! -L "${ttl_dir}/status" ]] || fail 'rehearsal-TTL status is absent or a symlink'
[[ "$(<"${ttl_dir}/status")" == restored ]] || fail 'normal workload certificate TTL is not restored'
[[ -f "${old_root}" && ! -L "${old_root}" ]] || fail 'old B01 public root is absent or a symlink'
[[ -f "${new_root}" && ! -L "${new_root}" ]] || fail 'new B01 public root is absent or a symlink'
[[ "$(federation_gitops_current_revision)" == "${runtime_revision}" ]] || fail 'runtime Git revision drifted before restart proof'

recover_stopped_cluster() {
  [[ -n "${stopped_cluster}" ]] || return 0
  docker start "$(federation_expected_node_container "${stopped_cluster}")" >/dev/null 2>&1 || true
  federation_connect_in_domain_networks >/dev/null 2>&1 || true
  federation_connect_p3_edge_networks >/dev/null 2>&1 || true
  federation_wait_for_cluster_ready "${stopped_cluster}" >/dev/null 2>&1 || true
}
trap recover_stopped_cluster EXIT

client_pod() {
  local cluster="$1"
  kubectl --context "kind-${cluster}" -n checkout get pod -l app=checkout-client \
    -o jsonpath='{.items[0].metadata.name}'
}

call_survivor_service() {
  local cluster="$1"
  local probe_id="$2"
  local pod
  pod="$(client_pod "${cluster}")"
  kubectl --context "kind-${cluster}" -n checkout exec "${pod}" -c curl -- \
    curl --fail --silent --show-error --max-time 10 \
      -H 'Connection: close' -H "X-Mesh-Loop-Probe-ID: ${probe_id}" \
      http://checkout.checkout.svc.cluster.local/
}

ha_endpoint_count() {
  local cluster="$1"
  local pod
  pod="$(client_pod "${cluster}")"
  "$(federation_istioctl)" --context "kind-${cluster}" \
    proxy-config endpoints "${pod}.checkout" \
    --cluster 'outbound|80||checkout.checkout.svc.cluster.local' -o json 2>/dev/null | \
    jq '[.[].hostStatuses[]] | length'
}

wait_for_two_ha_endpoints() {
  local cluster="$1"
  local count
  for _ in $(seq 1 120); do
    count="$(ha_endpoint_count "${cluster}" 2>/dev/null || printf '0')"
    [[ "${count}" -ge 2 ]] && return
    sleep 2
  done
  fail "${cluster} did not recover two in-domain HA endpoints"
}

wait_for_deployment_available() {
  local context="$1"
  local namespace="$2"
  local deployment="$3"
  local state
  for _ in $(seq 1 150); do
    if state="$(kubectl --context "${context}" -n "${namespace}" get deployment "${deployment}" -o json 2>/dev/null)" &&
      jq -e '(.spec.replicas // 0) > 0 and (.status.availableReplicas // 0) == .spec.replicas and (.status.updatedReplicas // 0) == .spec.replicas' \
        <<<"${state}" >/dev/null; then
      return
    fi
    sleep 2
  done
  fail "${context}/${namespace}/${deployment} did not become fully available"
}

wait_for_exact_ready_pod() {
  local context="$1"
  local namespace="$2"
  local selector="$3"
  local pods
  for _ in $(seq 1 150); do
    if pods="$(kubectl --context "${context}" -n "${namespace}" get pods -l "${selector}" -o json 2>/dev/null)" &&
      jq -e '.items | length == 1 and .[0].status.phase == "Running" and any(.[0].status.conditions[]?; .type == "Ready" and .status == "True")' \
        <<<"${pods}" >/dev/null; then
      return
    fi
    sleep 2
  done
  fail "${context}/${namespace}/${selector} did not converge to exactly one Ready pod"
}

wait_for_cluster_stack() {
  local cluster="$1"
  local context="kind-${cluster}"
  federation_wait_for_cluster_ready "${cluster}"
  wait_for_deployment_available "${context}" istio-system istiod
  wait_for_deployment_available "${context}" istio-system istio-eastwestgateway
  wait_for_deployment_available "${context}" checkout checkout
  wait_for_deployment_available "${context}" checkout checkout-client
  wait_for_deployment_available "${context}" checkout checkout-sibling-client
  wait_for_deployment_available "${context}" checkout-wrong checkout-wrong-client
  wait_for_exact_ready_pod "${context}" istio-system istio=pilot
  wait_for_exact_ready_pod "${context}" istio-system istio=eastwestgateway
  wait_for_exact_ready_pod "${context}" checkout app=checkout
  wait_for_exact_ready_pod "${context}" checkout app=checkout-client
  wait_for_exact_ready_pod "${context}" checkout app=checkout-sibling-client
  wait_for_exact_ready_pod "${context}" checkout-wrong app=checkout-wrong-client
}

assert_live_sidecar_flags() {
  local cluster="$1"
  local context="kind-${cluster}"
  local mesh
  local multiroot
  local proxies
  mesh="$(kubectl --context "${context}" -n istio-system get configmap istio -o jsonpath='{.data.mesh}')"
  grep -Fq 'PROXY_CONFIG_XDS_AGENT: "true"' <<<"${mesh}" || fail "${cluster} lost XDS-agent mesh metadata"
  multiroot="$(kubectl --context "${context}" -n istio-system get deployment istiod -o json | jq -r \
    '[.spec.template.spec.containers[] | select(.name == "discovery") | .env[]? | select(.name == "ISTIO_MULTIROOT_MESH") | .value] | first // ""')"
  [[ "${multiroot}" == true ]] || fail "${cluster} lost ISTIO_MULTIROOT_MESH=true"
  proxies="$(kubectl --context "${context}" get pods -A -o json | jq \
    '[.items[] | ((.spec.containers // []) + (.spec.initContainers // []))[]? | select(.name == "istio-proxy")]')"
  [[ "$(jq 'length' <<<"${proxies}")" -ge 5 ]] || fail "${cluster} has fewer than five participating sidecars/gateways"
  [[ "$(jq '[.[] | select([.env[]? | select(.name == "PROXY_CONFIG_XDS_AGENT" and .value == "true")] | length == 0)] | length' <<<"${proxies}")" == 0 ]] || \
    fail "${cluster} has a participating proxy without PROXY_CONFIG_XDS_AGENT=true"
}

assert_network_attachments() {
  local cluster
  local owner
  local network
  local actual
  local expected
  for cluster in b01-a b01-b; do
    network="$(federation_cluster_network "${cluster}")"
    expected="$(printf '%s\n' b01-a-control-plane b01-b-control-plane mgmt-control-plane | sort)"
    actual="$(docker network inspect "${network}" --format '{{range .Containers}}{{println .Name}}{{end}}' | sed '/^$/d' | sort)"
    [[ "${actual}" == "${expected}" ]] || fail "${network} attachment inventory drifted"
  done
  for owner in b02-a b02-b; do
    network="$(federation_p3_edge_network "${owner}")"
    expected="$(printf '%s\n' b01-a-control-plane b01-b-control-plane "${owner}-control-plane" | sort)"
    actual="$(docker network inspect "${network}" --format '{{range .Containers}}{{println .Name}}{{end}}' | sed '/^$/d' | sort)"
    [[ "${actual}" == "${expected}" ]] || fail "${network} attachment inventory drifted"
  done
  for cluster in b01-a b01-b; do
    for owner in b02-a b02-b; do
      federation_node_attached_to_network "$(federation_expected_node_container "${cluster}")" \
        "$(federation_cluster_network "${owner}")" && fail "${cluster} gained direct access to ${owner}'s internal network"
    done
  done
  return 0
}

run_full_matrix() {
  [[ "$(federation_gitops_current_revision)" == "${runtime_revision}" ]] || fail 'runtime Git changed during restart proof'
  P7_RUNTIME_REVISION="${runtime_revision}" \
  P7_OLD_B01_ROOT_CERT="${old_root}" \
  P7_NEW_B01_ROOT_CERT="${new_root}" \
  FEDERATION_P7_AUTHZ_EXPECTATION=revoked \
    "${ROOT_DIR}/tests/federation/p7-rotation-matrix.sh" post-old-root-removal
}

tests/federation/management-gitops.sh
run_full_matrix

for lost in "${restart_order[@]}"; do
  survivor="$(federation_cluster_peer "${lost}")"
  container="$(federation_expected_node_container "${lost}")"
  federation_target_cluster_owned "${lost}" || fail "${lost} is not provably federation-owned"
  wait_for_two_ha_endpoints "${survivor}"
  started_before="$(docker inspect -f '{{.State.StartedAt}}' "${container}")"
  stopped_cluster="${lost}"
  docker stop "${container}" >/dev/null
  sleep 10
  retained_endpoints="$(ha_endpoint_count "${survivor}" 2>/dev/null || printf '0')"
  [[ "${retained_endpoints}" -ge 1 ]] || fail "${survivor} lost every in-domain endpoint after ${lost} stopped"
  for attempt in {1..5}; do
    probe_id="p7-${lost}-down-${attempt}-$$-$(date +%s)"
    response="$(call_survivor_service "${survivor}" "${probe_id}")" || fail "${survivor} HA request ${attempt}/5 failed"
    [[ "${response}" == *"\"cluster\":\"${survivor}\""* ]] || \
      fail "${survivor} HA request ${attempt}/5 did not select the surviving cluster: ${response}"
  done
  printf '%s stopped; survivor=%s retained_eds_hosts=%s successful_new_connections=5\n' \
    "${lost}" "${survivor}" "${retained_endpoints}"

  docker start "${container}" >/dev/null
  federation_connect_in_domain_networks
  federation_connect_p3_edge_networks
  wait_for_cluster_stack "${lost}"
  wait_for_two_ha_endpoints "${survivor}"
  started_after="$(docker inspect -f '{{.State.StartedAt}}' "${container}")"
  [[ "${started_after}" != "${started_before}" ]] || fail "${lost} container start timestamp did not advance"
  stopped_cluster=''

  assert_network_attachments
  assert_live_sidecar_flags "${lost}"
  run_full_matrix
  printf '%s recovered; runtime=%s source=%s rotated-root=%s\n' \
    "${lost}" "${runtime_revision}" "${source_revision}" \
    "$(openssl x509 -in "${new_root}" -noout -fingerprint -sha256 | sed 's/^[^=]*=//')"
done

tests/federation/management-gitops.sh
[[ "$(federation_gitops_current_revision)" == "${runtime_revision}" ]] || fail 'runtime Git changed after restart proof'
trap - EXIT
printf 'PASS P7 restart: serial b01-a then b01-b full-node loss; five survivor connections per loss; exact network recovery; live flags; rotated-root trust, grant revocation, pass-through, SNI/SAN, peer identity, and four-cluster authorization matrix after each restart\n'
