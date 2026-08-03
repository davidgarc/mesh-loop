#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

for command_name in curl docker git jq kind kubectl openssl yq; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running

for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  federation_wait_for_target_conformance "${cluster}" 30 || \
    federation_die "${cluster} is not an exact conforming federation target"
done

state_dir="$(federation_state_dir)"
download_dir="${state_dir}/downloads"
argocd_manifest="${download_dir}/argocd-${FEDERATION_ARGOCD_VERSION}.yaml"
mkdir -p "${download_dir}"
chmod 0700 "${state_dir}" "${download_dir}"

federation_log 'Installing target-only runtime Git in mgmt'
kubectl --context kind-mgmt apply \
  -f "${ROOT_DIR}/gitops/federation/platform/mgmt/gitea.yaml" >/dev/null
kubectl --context kind-mgmt -n mesh-git rollout status deployment/federation-gitea --timeout=300s >/dev/null

federation_gitops_prepare_credentials
gitea_pod="$(kubectl --context kind-mgmt -n mesh-git get pod -l app.kubernetes.io/name=federation-gitea -o jsonpath='{.items[0].metadata.name}')"
password="$(<"$(federation_gitops_password_file)")"
if ! kubectl --context kind-mgmt -n mesh-git exec "${gitea_pod}" -- \
  su git -c 'gitea admin user list --config /data/gitea/conf/app.ini' 2>/dev/null | awk '{print $2}' | grep -Fxq "${FEDERATION_GITEA_USER}"; then
  kubectl --context kind-mgmt -n mesh-git exec "${gitea_pod}" -- \
    env FEDERATION_BOOTSTRAP_PASSWORD="${password}" sh -c \
    'su git -c "gitea admin user create --admin --username mesh --password ${FEDERATION_BOOTSTRAP_PASSWORD} --email mesh@example.local --must-change-password=false --config /data/gitea/conf/app.ini"' \
    >/dev/null
fi
unset password

pf_log="$(mktemp "${TMPDIR:-/tmp}/mesh-loop-federation-gitea.log.XXXXXX")"
pf_pid="$(federation_gitops_start_port_forward "${pf_log}")"
tmp_files=()
cleanup() {
  kill "${pf_pid}" >/dev/null 2>&1 || true
  for file in "${tmp_files[@]}"; do
    case "${file}" in "${TMPDIR:-/tmp}"/mesh-loop-federation-*) rm -f -- "${file}" ;; esac
  done
  rm -f -- "${pf_log}"
}
trap cleanup EXIT
federation_gitops_wait_for_gitea || federation_die 'target runtime Git did not become reachable'
if ! curl --silent --fail --netrc-file "$(federation_gitops_netrc_file)" \
  "http://127.0.0.1:${FEDERATION_GITEA_PORT}/api/v1/repos/${FEDERATION_GITEA_OWNER}/${FEDERATION_GITEA_REPO}" >/dev/null 2>&1; then
  curl --silent --fail --netrc-file "$(federation_gitops_netrc_file)" \
    -H 'Content-Type: application/json' -X POST \
    -d '{"name":"federation","private":false,"auto_init":false,"default_branch":"main"}' \
    "http://127.0.0.1:${FEDERATION_GITEA_PORT}/api/v1/user/repos" >/dev/null
fi

if [[ ! -s "${argocd_manifest}" ]]; then
  federation_log "Downloading pinned Argo CD ${FEDERATION_ARGOCD_VERSION} manifest"
  curl --fail --location --retry 3 \
    "https://raw.githubusercontent.com/argoproj/argo-cd/${FEDERATION_ARGOCD_VERSION}/manifests/install.yaml" \
    -o "${argocd_manifest}"
fi
kubectl --context kind-mgmt create namespace argocd --dry-run=client -o yaml | \
  kubectl --context kind-mgmt apply -f - >/dev/null
kubectl --context kind-mgmt -n argocd apply --server-side --force-conflicts \
  -f "${argocd_manifest}" >/dev/null
kubectl --context kind-mgmt -n argocd wait --for=condition=Available deployment --all --timeout=300s >/dev/null
kubectl --context kind-mgmt -n argocd rollout status statefulset/argocd-application-controller --timeout=300s >/dev/null

# Argo's default cluster cache attempts to list every discovered namespaced
# kind. Restrict it to this profile's declarative surface so the remote service
# account does not need a broad read role merely to initialize its cache.
resource_inclusions='- apiGroups: [""]
  kinds: ["ConfigMap", "Service", "ServiceAccount"]
  clusters: ["*"]
- apiGroups: ["apps"]
  kinds: ["Deployment"]
  clusters: ["*"]
- apiGroups: ["networking.istio.io"]
  kinds: ["ServiceEntry", "DestinationRule"]
  clusters: ["*"]
- apiGroups: ["security.istio.io"]
  kinds: ["PeerAuthentication", "AuthorizationPolicy"]
  clusters: ["*"]
- apiGroups: ["metallb.io"]
  kinds: ["IPAddressPool", "L2Advertisement"]
  clusters: ["*"]'
argocd_patch="$(jq -n --arg value "${resource_inclusions}" '{data:{"resource.inclusions":$value}}')"
kubectl --context kind-mgmt -n argocd patch configmap argocd-cm --type merge -p "${argocd_patch}" >/dev/null
kubectl --context kind-mgmt -n argocd rollout restart statefulset/argocd-application-controller >/dev/null
kubectl --context kind-mgmt -n argocd rollout status statefulset/argocd-application-controller --timeout=300s >/dev/null

apply_role() {
  local cluster="$1"
  local namespace="$2"
  local rules="$3"
  kubectl --context "kind-${cluster}" -n "${namespace}" apply -f - >/dev/null <<YAML
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: federation-argocd-manager
  namespace: ${namespace}
rules:
${cache_read_rules}
${rules}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: federation-argocd-manager
  namespace: ${namespace}
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: federation-argocd-manager
subjects:
  - kind: ServiceAccount
    name: federation-argocd-manager
    namespace: kube-system
YAML
}

cache_read_rules='  - apiGroups: [""]
    resources: ["configmaps", "services", "serviceaccounts"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["networking.istio.io"]
    resources: ["serviceentries", "destinationrules"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["security.istio.io"]
    resources: ["peerauthentications", "authorizationpolicies"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["metallb.io"]
    resources: ["ipaddresspools", "l2advertisements"]
    verbs: ["get", "list", "watch"]'
checkout_rules='  - apiGroups: [""]
    resources: ["serviceaccounts"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: ["networking.istio.io"]
    resources: ["serviceentries", "destinationrules"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]'
pricing_rules='  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: ["security.istio.io"]
    resources: ["authorizationpolicies"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]'
negative_rules='  - apiGroups: [""]
    resources: ["configmaps", "services", "serviceaccounts"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: ["security.istio.io"]
    resources: ["peerauthentications", "authorizationpolicies"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]'
mesh_rules='  - apiGroups: [""]
    resources: ["configmaps"]
    resourceNames: ["istio"]
    verbs: ["get", "update", "patch"]
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["list", "watch"]'
mesh_export_rules='  - apiGroups: [""]
    resources: ["configmaps"]
    resourceNames: ["istio"]
    verbs: ["get", "update", "patch"]
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["list", "watch"]
  - apiGroups: [""]
    resources: ["services"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]'
metallb_rules='  - apiGroups: ["metallb.io"]
    resources: ["ipaddresspools", "l2advertisements"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]'

for cluster in b01-a b01-b; do
  kubectl --context "kind-${cluster}" create namespace checkout-wrong --dry-run=client -o yaml | \
    kubectl --context "kind-${cluster}" apply -f - >/dev/null
  kubectl --context "kind-${cluster}" label namespace checkout-wrong istio-injection=enabled mesh-loop.dev/work-package=p5 --overwrite >/dev/null
  apply_role "${cluster}" checkout "${checkout_rules}"
  apply_role "${cluster}" checkout-wrong "${checkout_rules}"
  apply_role "${cluster}" istio-system "${mesh_rules}"
done
for cluster in b02-a b02-b; do
  kubectl --context "kind-${cluster}" create namespace pricing-negative --dry-run=client -o yaml | \
    kubectl --context "kind-${cluster}" apply -f - >/dev/null
  kubectl --context "kind-${cluster}" label namespace pricing-negative istio-injection=enabled mesh-loop.dev/work-package=p5 --overwrite >/dev/null
  apply_role "${cluster}" pricing "${pricing_rules}"
  apply_role "${cluster}" pricing-negative "${negative_rules}"
  apply_role "${cluster}" istio-system "${mesh_export_rules}"
  apply_role "${cluster}" metallb-system "${metallb_rules}"
done

for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  network="$(federation_cluster_network "${cluster}")"
  federation_connect_node_to_network mgmt "${network}"
  context="kind-${cluster}"
  kubectl --context "${context}" -n kube-system apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: federation-argocd-manager
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: federation-argocd-namespace-reader
rules:
  - apiGroups: [""]
    resources: ["namespaces"]
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: federation-argocd-namespace-reader
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: federation-argocd-namespace-reader
subjects:
  - kind: ServiceAccount
    name: federation-argocd-manager
    namespace: kube-system
---
apiVersion: v1
kind: Secret
metadata:
  name: federation-argocd-manager-token
  annotations:
    kubernetes.io/service-account.name: federation-argocd-manager
type: kubernetes.io/service-account-token
YAML
  token=''
  ca_data=''
  for _ in $(seq 1 60); do
    token="$(kubectl --context "${context}" -n kube-system get secret federation-argocd-manager-token -o jsonpath='{.data.token}' 2>/dev/null || true)"
    ca_data="$(kubectl --context "${context}" -n kube-system get secret federation-argocd-manager-token -o jsonpath='{.data.ca\.crt}' 2>/dev/null || true)"
    [[ -n "${token}" && -n "${ca_data}" ]] && break
    sleep 1
  done
  [[ -n "${token}" && -n "${ca_data}" ]] || federation_die "${cluster} GitOps token was not populated"
  bearer="$(printf '%s' "${token}" | base64 --decode)"
  server="https://$(federation_node_ipv4_on_network "${cluster}" "${network}"):6443"
  case "${cluster}" in
    b01-a | b01-b) managed_namespaces='checkout,checkout-wrong,istio-system' ;;
    b02-a | b02-b) managed_namespaces='pricing,pricing-negative,istio-system,metallb-system' ;;
  esac
  config_file="$(mktemp "${TMPDIR:-/tmp}/mesh-loop-federation-argocd-${cluster}.json.XXXXXX")"
  tmp_files+=("${config_file}")
  jq -n --arg bearer "${bearer}" --arg ca "${ca_data}" \
    '{bearerToken:$bearer,tlsClientConfig:{insecure:false,caData:$ca}}' >"${config_file}"
  chmod 0600 "${config_file}"
  kubectl --context kind-mgmt -n argocd create secret generic "argocd-cluster-federation-${cluster}" \
    --from-literal="name=${cluster}" --from-literal="server=${server}" \
    --from-literal="namespaces=${managed_namespaces}" --from-literal='clusterResources=false' \
    --from-file="config=${config_file}" \
    --dry-run=client -o yaml | kubectl --context kind-mgmt -n argocd apply -f - >/dev/null
  kubectl --context kind-mgmt -n argocd label secret "argocd-cluster-federation-${cluster}" \
    argocd.argoproj.io/secret-type=cluster mesh-loop.dev/credential-purpose=management \
    mesh-loop.dev/profile=federation --overwrite >/dev/null
  unset token bearer ca_data
done

worktree="$(federation_gitops_worktree)"
mkdir -p "$(federation_gitops_dir)"
chmod 0700 "$(federation_gitops_dir)"
if [[ ! -d "${worktree}/.git" ]]; then
  mkdir -p "${worktree}"
  federation_git -C "${worktree}" init -b main >/dev/null
  federation_git -C "${worktree}" config user.name 'mesh-loop federation reconciler'
  federation_git -C "${worktree}" config user.email 'federation@mesh-loop.local'
  federation_git -C "${worktree}" remote add origin "$(federation_gitops_remote_url)"
fi
for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
  mkdir -p "${worktree}/clusters/${cluster}"
  config_file="${worktree}/clusters/${cluster}/10-p4-mesh-config.yaml"
  kubectl --context "kind-${cluster}" -n istio-system get configmap istio -o json | \
    jq '{apiVersion,kind,metadata:{name:.metadata.name,namespace:.metadata.namespace,labels:.metadata.labels},data}' | \
    yq eval -P >"${config_file}"
done
for cluster in b01-a b01-b; do
  cp "${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b01-import/${cluster}.yaml" \
    "${worktree}/clusters/${cluster}/20-p3-import.yaml"
done
for cluster in b02-a b02-b; do
  cp "${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b02-export/${cluster}.yaml" \
    "${worktree}/clusters/${cluster}/20-p3-export.yaml"
  cp "${ROOT_DIR}/gitops/federation/federation/b01-to-b02/b02-authentication/pricing-default-deny.yaml" \
    "${worktree}/clusters/${cluster}/30-p4-pricing-default-deny.yaml"
done
revision="$(federation_gitops_commit_push 'p4: adopt accepted federation intent')"

kubectl --context kind-mgmt apply -f "${ROOT_DIR}/gitops/federation/argocd/project-applications.yaml" >/dev/null
federation_gitops_wait_revision "${revision}" || federation_die "Argo CD did not reconcile all federation Applications to ${revision}"
federation_log "Management GitOps accepted: runtime Git and all four Argo Applications reconciled at ${revision}"
