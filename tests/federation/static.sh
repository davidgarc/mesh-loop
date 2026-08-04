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
expected_p3_edge_owners=(b02-a b02-b)
expected_p3_edge_networks=(mesh-loop-federation-edge-b02-a mesh-loop-federation-edge-b02-b)
expected_p3_edge_subnets=(10.216.0.0/16 10.217.0.0/16)
expected_p3_gateway_ips=(10.216.255.200 10.217.255.200)
expected_p3_hosts=(pricing-b02-a.pricing.svc.cluster.local pricing-b02-b.pricing.svc.cluster.local)
expected_scripts=(common.sh gitops-runtime.sh 00-preflight.sh 10-kind.sh 20-pki.sh 30-gitops.sh 40-in-domain-remote-secrets.sh 41-management-gitops.sh 50-b02-export-b01-import.sh 51-b02-export-b01-import-rollback.sh 52-public-bundles.sh 53-public-bundles-rollback.sh 54-p5-fixtures.sh 55-exact-authorization-diagnostic.sh 55-exact-authorization-revoke.sh 56-exact-authorization-rollback.sh 57-p5-gitops-state.sh 58-portal.sh 59-p6-trust-state.sh 60-rotation.sh 61-upgrade.sh 62-upgrade-canary.sh p7-rotation-lib.sh status.sh down.sh nuke.sh)

fail() {
  printf 'FAIL P4 static: %s\n' "$*" >&2
  exit 1
}

[[ "${FEDERATION_CLUSTERS[*]}" == "${expected_clusters[*]}" ]] || fail 'canonical target list drifted'
[[ "${FEDERATION_KIND_VERSION}" == 'v0.31.0' ]] || fail 'Kind pin drifted'
[[ "${FEDERATION_KUBERNETES_VERSION}" == 'v1.35.0' ]] || fail 'Kubernetes pin drifted'
[[ "${FEDERATION_NODE_IMAGE}" == 'kindest/node:v1.35.0@sha256:452d707d4862f52530247495d180205e029056831160e22870e37e3f6c1ac31f' ]] || fail 'node image digest drifted'
[[ "${FEDERATION_ISTIO_VERSION}" == '1.30.3' ]] || fail 'Istio target pin drifted'
[[ "${FEDERATION_GATEWAY_API_VERSION}" == 'v1.5.1' ]] || fail 'Gateway API target pin drifted'
[[ "${FEDERATION_IN_DOMAIN_REMOTE_PAIRS[*]}" == 'b01-a:b01-b b01-b:b01-a b02-a:b02-b b02-b:b02-a' ]] || \
  fail 'remote-secret graph is not the exact two in-domain pairs'
grep -Fq 'apply --server-side' infra/bootstrap/federation/40-in-domain-remote-secrets.sh || \
  fail 'remote-secret installation can persist credentials in client-side apply metadata'
grep -Fq 'kubectl.kubernetes.io/last-applied-configuration-' infra/bootstrap/federation/40-in-domain-remote-secrets.sh || \
  fail 'remote-secret installation does not remove credential-bearing apply metadata'
[[ "${FEDERATION_P3_EDGE_OWNERS[*]}" == "${expected_p3_edge_owners[*]}" ]] || fail 'P3 edge-owner list drifted'
[[ "${FEDERATION_B01_MESH_ID}" == 'b01-mesh' && "${FEDERATION_B02_MESH_ID}" == 'b02-mesh' ]] || fail 'mesh IDs drifted'
[[ "${FEDERATION_B01_TRUST_DOMAIN}" == 'b01.mesh.local' && "${FEDERATION_B02_TRUST_DOMAIN}" == 'b02.mesh.local' ]] || \
  fail 'trust domains drifted'
[[ "${FEDERATION_B01_MESH_ID}" != "${FEDERATION_B02_MESH_ID}" ]] || fail 'B01/B02 mesh IDs must differ'
[[ "${FEDERATION_B01_TRUST_DOMAIN}" != "${FEDERATION_B02_TRUST_DOMAIN}" ]] || fail 'B01/B02 trust domains must differ'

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

for index in 0 1; do
  owner="${expected_p3_edge_owners[${index}]}"
  [[ "$(federation_p3_edge_network "${owner}")" == "${expected_p3_edge_networks[${index}]}" ]] || fail "${owner} P3 edge-network name drifted"
  [[ "$(federation_p3_edge_network_subnet "${owner}")" == "${expected_p3_edge_subnets[${index}]}" ]] || fail "${owner} P3 edge subnet drifted"
  [[ "$(federation_p3_gateway_ip "${owner}")" == "${expected_p3_gateway_ips[${index}]}" ]] || fail "${owner} P3 gateway IP drifted"
  [[ "$(federation_p3_service_host "${owner}")" == "${expected_p3_hosts[${index}]}" ]] || fail "${owner} P3 host drifted"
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
bash -n tests/federation/pki-boundaries.sh
bash -n tests/federation/in-domain-multicluster.sh
grep -Fq 'wait_for_metallb_webhook "${lost}" "${metallb_controller_id_before}" "${metallb_speaker_id_before}"' tests/federation/in-domain-multicluster.sh || \
  fail 'P2 restart recovery does not gate later phases on the MetalLB webhook'
grep -Fq 'apply --dry-run=server' tests/federation/in-domain-multicluster.sh || \
  fail 'P2 MetalLB recovery gate does not invoke the live validating webhook without mutation'
grep -Fq -- '--request-timeout=10s' tests/federation/in-domain-multicluster.sh || \
  fail 'P2 MetalLB recovery gate does not bound each live webhook request'
grep -Fq "component in (controller,speaker)" tests/federation/in-domain-multicluster.sh || \
  fail 'P2 MetalLB recovery gate does not bind both post-restart pod generations'
grep -Fq 'stable_successes >= 3' tests/federation/in-domain-multicluster.sh || \
  fail 'P2 MetalLB recovery gate does not require repeated webhook success on one stable pod generation'
if sed -n '/^federation_target_cluster_owned()/,/^}/p' infra/bootstrap/federation/common.sh | \
  grep -Fq 'federation_kind_cluster_exists'; then
  fail 'exact target ownership still depends on a redundant transient Kind inventory query'
fi
grep -Fq 'docker container inspect "${container}"' infra/bootstrap/federation/down.sh || \
  fail 'target teardown still depends only on transient Kind inventory'
bash -n tests/federation/b01-to-b02.sh
bash -n tests/federation/bound-public-roots.sh
bash -n tests/federation/p5-static.sh
bash -n tests/federation/exact-authorization.sh
bash -n tests/federation/management-gitops.sh
bash -n tests/federation/p6-trustless.sh
bash -n tests/federation/p6-static.sh
bash -n tests/federation/portal-guided.sh
bash -n tests/federation/cleanup.sh
bash -n tests/federation/p7-rotation-matrix.sh
bash -n tests/federation/p7-rotation-static.sh
bash -n tests/federation/p7-restart.sh
bash -n tests/federation/p7-restart-static.sh
bash -n tests/federation/p7-upgrade-matrix.sh
bash -n tests/federation/p7-upgrade-static.sh
bash -n tests/federation/p7-clean-room.sh
bash -n tests/federation/p7-clean-room-static.sh
bash -n tests/federation/validate-evidence.sh

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck infra/bootstrap/federation/*.sh tests/federation/*.sh || fail 'shellcheck failed'
fi

if rg -n -i '(ambient|ztunnel|waypoint|trustDomainAliases)' infra/kind/federation; then
  fail 'target Kind configuration contains a prohibited data-plane mode or trust alias'
fi
if rg -n '(BEGIN ([A-Z]+ )?PRIVATE KEY|client-key-data:|client-certificate-data:|token:)' \
  infra/kind/federation infra/bootstrap/federation gitops/federation; then
  fail 'tracked federation target contains private-key, kubeconfig, or bearer-token content'
fi

federation_yaml_count="$(rg --files gitops/federation -g '*.yaml' | wc -l | tr -d ' ')"
[[ "${federation_yaml_count}" == '32' ]] || fail "expected 16 P2 plus 4 P3 plus 3 P4 plus 6 P5 plus 2 management GitOps plus 1 P6 portal YAML manifests; found ${federation_yaml_count}"
if command -v yq >/dev/null 2>&1; then
  while IFS= read -r manifest; do
    yq eval '.' "${manifest}" >/dev/null || fail "YAML parse failed for ${manifest}"
  done < <(rg --files gitops/federation -g '*.yaml' | sort)
fi

for domain in b01 b02; do
  values="gitops/federation/domains/${domain}/mesh-config/istiod-values.yaml"
  grep -Fq "meshID: ${domain}-mesh" "${values}" || fail "${domain} mesh ID is not exact"
  grep -Fq "trustDomain: ${domain}.mesh.local" "${values}" || fail "${domain} trust domain is not exact"
  grep -Fq 'ISTIO_MULTIROOT_MESH: "true"' "${values}" || fail "${domain} lacks the Istiod multi-root gate"
  grep -Fq 'PROXY_CONFIG_XDS_AGENT: "true"' "${values}" || fail "${domain} lacks the sidecar XDS-agent gate"
  grep -Fq 'probe=%REQ(X-MESH-LOOP-PROBE-ID)%' "${values}" || fail "${domain} access log lacks a probe correlation ID"
  gateway="gitops/federation/domains/${domain}/mesh-config/eastwest-gateway.yaml"
  grep -Fq 'number: 15443' "${gateway}" || fail "${domain} east-west gateway lacks port 15443"
  grep -Fq 'mode: AUTO_PASSTHROUGH' "${gateway}" || fail "${domain} east-west gateway is not pass-through"
done

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  app="$(federation_cluster_app_name "${cluster}")"
  platform="gitops/federation/platform/${cluster}/istiod-values.yaml"
  workload="gitops/federation/apps/${cluster}/${app}.yaml"
  grep -Fq "clusterName: ${cluster}" "${platform}" || fail "${cluster} clusterName drifted"
  grep -Fq "network: $(federation_cluster_mesh_network "${cluster}")" "${platform}" || fail "${cluster} mesh network drifted"
  [[ "$(grep -c 'PROXY_CONFIG_XDS_AGENT' "${workload}")" == '2' ]] || fail "${cluster} must pin XDS-agent metadata on both workload deployments"
  grep -Fq "mesh-loop.dev/cluster: ${cluster}" "${workload}" || fail "${cluster} workload marker is absent"
  grep -Fq "name: ${app}-${cluster}" "${workload}" || fail "${cluster} lacks its deterministic endpoint service"
  grep -Fq 'mode: STRICT' "${workload}" || fail "${cluster} service is not strict mTLS"
done

if rg -n 'istio\.io/dataplane-mode:[[:space:]]*ambient|kind:[[:space:]]*Waypoint|trustDomainAliases|caCertificates' \
  gitops/federation; then
  fail 'federation manifests contain ambient, committed root values, or alias state'
fi
if rg -n -i '(ztunnel|waypoint)' gitops/federation -g '*.yaml'; then
  fail 'P2 manifests contain a prohibited ambient component'
fi
if rg -n '(credentialName:|mode:[[:space:]]*(SIMPLE|MUTUAL)|http:|http2:)' \
  gitops/federation/domains/*/mesh-config/eastwest-gateway.yaml; then
  fail 'P2 east-west gateways contain terminating or HTTP behavior'
fi
if rg -n 'b02|pricing' gitops/federation/domains/b01 gitops/federation/platform/b01-* gitops/federation/apps/b01-*; then
  fail 'B01 desired state contains a B02 hostname, trust, route, or workload reference'
fi
if rg -n 'b01|checkout' gitops/federation/domains/b02 gitops/federation/platform/b02-* gitops/federation/apps/b02-*; then
  fail 'B02 desired state contains a B01 hostname, trust, route, or workload reference'
fi

p3_root='gitops/federation/federation/b01-to-b02'
[[ "$(rg --files "${p3_root}/b01-import" -g '*.yaml' | sort | tr '\n' ' ')" == "${p3_root}/b01-import/b01-a.yaml ${p3_root}/b01-import/b01-b.yaml " ]] || \
  fail 'P3 B01 import file inventory is not exact'
[[ "$(rg --files "${p3_root}/b02-export" -g '*.yaml' | sort | tr '\n' ' ')" == "${p3_root}/b02-export/b02-a.yaml ${p3_root}/b02-export/b02-b.yaml " ]] || \
  fail 'P3 B02 export file inventory is not exact'
cmp -s "${p3_root}/b01-import/b01-a.yaml" "${p3_root}/b01-import/b01-b.yaml" || fail 'B01 imports do not declare the same exact route set'
[[ "$(rg -l '^kind: ServiceEntry$' "${p3_root}/b01-import" -g '*.yaml' | sort | tr '\n' ' ')" == "${p3_root}/b01-import/b01-a.yaml ${p3_root}/b01-import/b01-b.yaml " ]] || \
  fail 'ServiceEntry imports exist outside the two B01-owned declarations'
for index in 0 1; do
  owner="${expected_p3_edge_owners[${index}]}"
  host="${expected_p3_hosts[${index}]}"
  gateway_ip="${expected_p3_gateway_ips[${index}]}"
  export_manifest="${p3_root}/b02-export/${owner}.yaml"
  for source in b01-a b01-b; do
    import_manifest="${p3_root}/b01-import/${source}.yaml"
    grep -Fq -- "- ${host}" "${import_manifest}" || fail "${source} lacks import ${host}"
    grep -Fq "sni: outbound_.80_._.${host}" "${import_manifest}" || fail "${source}/${host} encoded SNI drifted"
    grep -Fq 'mode: ISTIO_MUTUAL' "${import_manifest}" || fail "${source}/${host} is not ISTIO_MUTUAL"
    grep -Fq -- '- spiffe://b02.mesh.local/ns/pricing/sa/pricing' "${import_manifest}" || fail "${source}/${host} SAN pin drifted"
    grep -Fq "address: ${gateway_ip}" "${import_manifest}" || fail "${source}/${host} edge gateway drifted"
    grep -Fq 'http: 15443' "${import_manifest}" || fail "${source}/${host} gateway port drifted"
  done
  grep -Fq "host: ${host}" "${export_manifest}" || fail "${owner} export host drifted"
  grep -Fq "encodedSNI: outbound_.80_._.${host}" "${export_manifest}" || fail "${owner} export SNI drifted"
  grep -Fq 'serverSAN: spiffe://b02.mesh.local/ns/pricing/sa/pricing' "${export_manifest}" || fail "${owner} export SAN drifted"
  grep -Fq "gatewayAddress: ${gateway_ip}" "${export_manifest}" || fail "${owner} export gateway drifted"
  grep -Fq "loadBalancerIP: ${gateway_ip}" "${export_manifest}" || fail "${owner} LB Service address drifted"
  grep -Fq 'port: 15443' "${export_manifest}" || fail "${owner} LB Service lacks 15443"
done
if rg -n 'b02-to-b01|spiffe://b01\.mesh\.local|kind:[[:space:]]*AuthorizationPolicy|caCertificates|trustDomainAliases|client-key-data:|client-certificate-data:' \
  "${p3_root}/b01-import" "${p3_root}/b02-export"; then
  fail 'P3 route contains reverse, P4, foreign-root, alias, or cross-domain credential state'
fi
[[ "$(rg -c '^kind: ServiceEntry$' "${p3_root}/b01-import"/*.yaml | awk -F: '{sum += $2} END {print sum}')" == '4' ]] || fail 'P3 must declare exactly two imports in each B01 cluster'
[[ "$(rg -c '^kind: DestinationRule$' "${p3_root}/b01-import"/*.yaml | awk -F: '{sum += $2} END {print sum}')" == '4' ]] || fail 'P3 must declare exactly two matching TLS routes in each B01 cluster'

p4_bundle_root="${p3_root}/public-bundles"
p4_policy="${p3_root}/b02-authentication/pricing-default-deny.yaml"
[[ "$(rg --files "${p4_bundle_root}" -g '*.yaml' | sort | tr '\n' ' ')" == "${p4_bundle_root}/b01-trust-b02.yaml ${p4_bundle_root}/b02-trust-b01.yaml " ]] || \
  fail 'P4 public-bundle contract inventory is not exact'
[[ -f "${p4_policy}" ]] || fail 'P4 B02 empty default-deny is absent'
grep -Fq 'foreignTrustDomain: b02.mesh.local' "${p4_bundle_root}/b01-trust-b02.yaml" || fail 'B01 contract does not bind only B02 trust'
grep -Fq 'publicRootSource: runtime:pki/b02/root-cert.pem' "${p4_bundle_root}/b01-trust-b02.yaml" || fail 'B01 contract public-root source drifted'
grep -Fq 'foreignTrustDomain: b01.mesh.local' "${p4_bundle_root}/b02-trust-b01.yaml" || fail 'B02 contract does not bind only B01 trust'
grep -Fq 'publicRootSource: runtime:pki/b01/root-cert.pem' "${p4_bundle_root}/b02-trust-b01.yaml" || fail 'B02 contract public-root source drifted'
[[ "$(rg -l '^kind: AuthorizationPolicy$' "${p3_root}/b02-authentication" -g '*.yaml' | wc -l | tr -d ' ')" == '1' ]] || fail 'P4 must contain exactly one reusable empty-deny policy manifest'
yq eval -o=json '.' "${p4_policy}" | jq -e '
  .metadata.namespace == "pricing" and
  .metadata.name == "pricing-federation-default-deny" and
  .metadata.labels["mesh-loop.dev/work-package"] == "p4" and
  .metadata.labels["mesh-loop.dev/owner"] == "b02" and
  .spec.action == "ALLOW" and
  .spec.selector.matchLabels == {"app":"pricing"} and
  ((.spec.rules // []) | length == 0) and
  ((.spec | keys | sort) == ["action","selector"])
' >/dev/null || fail 'P4 policy is not the exact B02-owned empty-ALLOW pricing default-deny'
if rg -n 'principals:|serviceAccounts:|namespaces:|ipBlocks:|remoteIpBlocks:|notPrincipals:|rules:|spiffe://b01\.mesh\.local|\*' \
  "${p4_bundle_root}" "${p4_policy}"; then
  fail 'P4 desired state contains a principal, rule, wildcard, or premature P5 grant'
fi
if rg -n 'BEGIN CERTIFICATE|BEGIN ([A-Z]+ )?PRIVATE KEY|client-key-data:|client-certificate-data:|token:' \
  "${p4_bundle_root}" "${p4_policy}"; then
  fail 'P4 Git desired state embeds certificate, private-key, or credential content'
fi

for target in federation-preflight federation-up federation-pki federation-gitops federation-in-domain federation-p3-apply federation-p3-rollback federation-p4-apply federation-p4-rollback federation-p5-apply federation-p5-revoke federation-p5-fixtures federation-p5-diagnostic-grant federation-p5-diagnostic-revoke federation-p5-rollback federation-status federation-acceptance-p1 federation-acceptance-p2 federation-acceptance-p3 federation-acceptance-p4 federation-acceptance-p5 federation-portal federation-acceptance-p6 federation-p7-static federation-p7-rotation-shorten-ttl federation-p7-rotation-prepare federation-p7-rotation-overlap federation-p7-rotation-b01-a federation-p7-rotation-b01-b federation-p7-rotation-retire federation-p7-rotation-restore-ttl federation-p7-rotation-recover-ttl federation-p7-rotation-rollback federation-p7-emergency-revoke federation-p7-emergency-recover federation-p7-restart federation-p7-upgrade-plan federation-p7-upgrade-preflight federation-p7-upgrade-canary federation-p7-upgrade-restore federation-p7-clean-room-plan federation-acceptance-p7 federation-down federation-nuke; do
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
printf 'PASS P4 static: P3 preserved; exact public-root contracts and B02 empty default-deny; no embedded root, exact grant, reverse route, alias, or credential\n'
