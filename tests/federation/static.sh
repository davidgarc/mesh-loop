#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT_DIR}"

# shellcheck source=../../infra/bootstrap/federation/common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

BASELINE_SHA="2228362abe9a8c14995b299fffe6e5f58bae6c56"
expected_clusters=(mgmt b01-a b01-b b02-a b02-b)
expected_networks=(mesh-loop-federation-mgmt mesh-loop-federation-b01-a mesh-loop-federation-b01-b mesh-loop-federation-b02-a mesh-loop-federation-b02-b)
expected_network_subnets=(10.211.0.0/16 10.212.0.0/16 10.213.0.0/16 10.214.0.0/16 10.215.0.0/16)
expected_scripts=(common.sh 00-preflight.sh 10-kind.sh status.sh down.sh)

fail() {
  printf 'FAIL P1 static: %s\n' "$*" >&2
  exit 1
}

[[ "${FEDERATION_CLUSTERS[*]}" == "${expected_clusters[*]}" ]] || fail 'canonical target list drifted'
[[ "${FEDERATION_KIND_VERSION}" == 'v0.31.0' ]] || fail 'Kind pin drifted'
[[ "${FEDERATION_KUBERNETES_VERSION}" == 'v1.35.0' ]] || fail 'Kubernetes pin drifted'
[[ "${FEDERATION_NODE_IMAGE}" == 'kindest/node:v1.35.0@sha256:452d707d4862f52530247495d180205e029056831160e22870e37e3f6c1ac31f' ]] || fail 'node image digest drifted'
[[ "${FEDERATION_ISTIO_VERSION}" == '1.30.3' ]] || fail 'Istio target pin drifted'
[[ "${FEDERATION_GATEWAY_API_VERSION}" == 'v1.5.1' ]] || fail 'Gateway API target pin drifted'

for index in 0 1 2 3 4; do
  cluster="${expected_clusters[${index}]}"
  [[ "$(federation_cluster_network "${cluster}")" == "${expected_networks[${index}]}" ]] || fail "${cluster} network name drifted"
  [[ "$(federation_cluster_network_subnet "${cluster}")" == "${expected_network_subnets[${index}]}" ]] || fail "${cluster} Docker subnet drifted"
  config="infra/kind/federation/${cluster}.yaml"
  [[ -f "${config}" ]] || fail "missing ${config}"
  [[ "$(grep -c 'role: control-plane' "${config}")" == '1' ]] || fail "${config} must define exactly one control-plane node"
  [[ "$(grep -cF "image: ${FEDERATION_NODE_IMAGE}" "${config}")" == '1' ]] || fail "${config} does not use the pinned digest"
  grep -Fq "mesh-loop.dev/profile=federation" "${config}" || fail "${config} lacks the profile label"
  grep -Fq "mesh-loop.dev/cluster=${cluster}" "${config}" || fail "${config} lacks its exact cluster label"
done

grep -Fq 'mesh-loop.dev/role=management' infra/kind/federation/mgmt.yaml || fail 'mgmt is not marked management-only'
if grep -Eq 'mesh-loop.dev/domain=' infra/kind/federation/mgmt.yaml; then
  fail 'mgmt must not carry a workload business-domain label'
fi
for cluster in b01-a b01-b; do
  grep -Fq 'mesh-loop.dev/domain=b01' "infra/kind/federation/${cluster}.yaml" || fail "${cluster} is not isolated to B01"
done
for cluster in b02-a b02-b; do
  grep -Fq 'mesh-loop.dev/domain=b02' "infra/kind/federation/${cluster}.yaml" || fail "${cluster} is not isolated to B02"
done

pod_subnet_count="$(awk '/podSubnet:/ {print $2}' infra/kind/federation/*.yaml | sort -u | wc -l | tr -d ' ')"
service_subnet_count="$(awk '/serviceSubnet:/ {print $2}' infra/kind/federation/*.yaml | sort -u | wc -l | tr -d ' ')"
[[ "${pod_subnet_count}" == '5' ]] || fail 'pod subnets are not unique across all five clusters'
[[ "${service_subnet_count}" == '5' ]] || fail 'service subnets are not unique across all five clusters'

for script in "${expected_scripts[@]}"; do
  path="infra/bootstrap/federation/${script}"
  [[ -f "${path}" ]] || fail "missing ${path}"
  bash -n "${path}" || fail "shell syntax failed for ${path}"
done
bash -n tests/federation/static.sh
bash -n tests/federation/topology.sh
bash -n tests/federation/cleanup.sh

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck infra/bootstrap/federation/*.sh tests/federation/*.sh || fail 'shellcheck failed'
fi

if rg -n -i '(ambient|ztunnel|waypoint|trustDomainAliases)' infra/kind/federation; then
  fail 'target Kind configuration contains a prohibited data-plane mode or trust alias'
fi
if rg -n '(BEGIN ([A-Z]+ )?PRIVATE KEY|client-key-data:|client-certificate-data:|token:)' \
  infra/kind/federation infra/bootstrap/federation; then
  fail 'tracked federation topology contains private-key, kubeconfig, or bearer-token content'
fi

for target in federation-preflight federation-up federation-status federation-acceptance-p1 federation-down federation-nuke; do
  grep -Eq "^${target}:" Makefile || fail "Makefile is missing ${target}"
done
federation_make="$(awk '
  /^federation-[a-z0-9-]+:/ {capture=1}
  capture && /^[^[:space:]#].*:/ && !/^federation-/ {capture=0}
  capture {print}
' Makefile)"
if rg -n 'infra/bootstrap/(down|nuke)\.sh|\$\(MAKE\) (down|nuke)' <<<"${federation_make}"; then
  fail 'federation lifecycle reuses a destructive baseline entry point'
fi

# Re-hash every pre-existing file under the immutable baseline product paths.
# Additive federation subdirectories do not participate in this comparison.
baseline_paths=(infra/kind infra/bootstrap infra/lib gitops portal apps demos tests/acceptance tests/smoke.sh)
while IFS= read -r path; do
  [[ -n "${path}" ]] || continue
  [[ -f "${path}" ]] || fail "immutable baseline file disappeared: ${path}"
  expected_object="$(git rev-parse "${BASELINE_SHA}:${path}")"
  actual_object="$(git hash-object "${path}")"
  [[ "${actual_object}" == "${expected_object}" ]] || fail "immutable baseline file changed: ${path}"
done < <(git ls-tree -r --name-only "${BASELINE_SHA}" -- "${baseline_paths[@]}")

git diff --check || fail 'git diff --check failed'
printf 'PASS P1 static: exact additive topology, pins, scope, and lifecycle safety\n'
