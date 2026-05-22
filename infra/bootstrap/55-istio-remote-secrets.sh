#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase3_cmds
ensure_docker_running

for cluster in east west; do
  if ! kind_cluster_exists "${cluster}"; then
    die "Kind cluster ${cluster} does not exist; run infra/bootstrap/00-kind.sh first"
  fi
  export_kind_kubeconfig "${cluster}"
done

remote_secret_dir() {
  local cluster="$1"
  printf '%s/gitops/platform/%s/remote-secrets\n' "${ROOT_DIR}" "${cluster}"
}

remote_kubeconfig() {
  local remote_cluster="$1"
  local ca_data="$2"
  local server="$3"
  local token="$4"

  cat <<YAML
apiVersion: v1
kind: Config
preferences: {}
current-context: ${remote_cluster}
contexts:
  - name: ${remote_cluster}
    context:
      cluster: ${remote_cluster}
      user: ${remote_cluster}
clusters:
  - name: ${remote_cluster}
    cluster:
      certificate-authority-data: ${ca_data}
      server: ${server}
users:
  - name: ${remote_cluster}
    user:
      token: ${token}
YAML
}

write_remote_secret() {
  local local_cluster="$1"
  local remote_cluster="$2"
  local out_dir
  local context
  local token_b64
  local ca_data
  local token
  local server
  local kubeconfig

  out_dir="$(remote_secret_dir "${local_cluster}")"
  mkdir -p "${out_dir}"

  context="$(kind_context "${remote_cluster}")"
  token_b64="$(kubectl --context "${context}" -n kube-system get secret argocd-manager-token -o jsonpath='{.data.token}')"
  ca_data="$(kubectl --context "${context}" -n kube-system get secret argocd-manager-token -o jsonpath='{.data.ca\.crt}')"
  token="$(printf '%s' "${token_b64}" | base64 --decode)"
  server="https://$(cluster_api_server_ip "${remote_cluster}"):6443"
  kubeconfig="$(remote_kubeconfig "${remote_cluster}" "${ca_data}" "${server}" "${token}")"

  log "Writing Istio remote secret for ${remote_cluster} into ${local_cluster}"
  if [[ -f "${out_dir}/istio-remote-secret-${remote_cluster}.yaml" && ! -w "${out_dir}/istio-remote-secret-${remote_cluster}.yaml" ]]; then
    log "Keeping existing non-writable generated remote secret ${out_dir}/istio-remote-secret-${remote_cluster}.yaml"
  else
  cat >"${out_dir}/istio-remote-secret-${remote_cluster}.yaml" <<YAML
apiVersion: v1
kind: Secret
metadata:
  name: istio-remote-secret-${remote_cluster}
  namespace: istio-system
  labels:
    app.kubernetes.io/part-of: mesh-loop
    istio/multiCluster: "true"
  annotations:
    networking.istio.io/cluster: ${remote_cluster}
    mesh-loop.dev/demo-secret: "true"
    mesh-loop.dev/warning: "Demo-only remote cluster credential. Do not use in production."
type: Opaque
stringData:
  ${remote_cluster}: |
$(printf '%s\n' "${kubeconfig}" | sed 's/^/    /')
YAML
  fi

  log "Writing Kiali remote cluster secret for ${remote_cluster} into ${local_cluster}"
  if [[ -f "${out_dir}/kiali-remote-secret-${remote_cluster}.yaml" && ! -w "${out_dir}/kiali-remote-secret-${remote_cluster}.yaml" ]]; then
    log "Keeping existing non-writable generated remote secret ${out_dir}/kiali-remote-secret-${remote_cluster}.yaml"
  else
  cat >"${out_dir}/kiali-remote-secret-${remote_cluster}.yaml" <<YAML
apiVersion: v1
kind: Secret
metadata:
  name: kiali-remote-secret-${remote_cluster}
  namespace: istio-system
  labels:
    app.kubernetes.io/part-of: mesh-loop
    kiali.io/multiCluster: "true"
  annotations:
    kiali.io/cluster: ${remote_cluster}
    mesh-loop.dev/demo-secret: "true"
    mesh-loop.dev/warning: "Demo-only Kiali remote cluster credential. Do not use in production."
type: Opaque
stringData:
  ${remote_cluster}: |
$(printf '%s\n' "${kubeconfig}" | sed 's/^/    /')
YAML
  fi

  log "Writing direct-chart Kiali multi-cluster secret for ${remote_cluster} into ${local_cluster}"
  if [[ -f "${out_dir}/kiali-multi-cluster-secret.yaml" && ! -w "${out_dir}/kiali-multi-cluster-secret.yaml" ]]; then
    log "Keeping existing non-writable generated remote secret ${out_dir}/kiali-multi-cluster-secret.yaml"
  else
  cat >"${out_dir}/kiali-multi-cluster-secret.yaml" <<YAML
apiVersion: v1
kind: Secret
metadata:
  name: kiali-multi-cluster-secret
  namespace: istio-system
  labels:
    app.kubernetes.io/part-of: mesh-loop
    kiali.io/multiCluster: "true"
    kiali.io/kiali-multi-cluster-secret: "true"
  annotations:
    mesh-loop.dev/demo-secret: "true"
    mesh-loop.dev/warning: "Demo-only Kiali remote cluster credential. Do not use in production."
type: Opaque
stringData:
  ${remote_cluster}: |
$(printf '%s\n' "${kubeconfig}" | sed 's/^/    /')
YAML
  fi
}

write_remote_secret east west
write_remote_secret west east

apply_remote_secret_manifests() {
  local cluster="$1"
  local context

  context="$(kind_context "${cluster}")"
  if ! kubectl --context "${context}" get namespace istio-system >/dev/null 2>&1; then
    warn "istio-system is not present on ${context}; remote secrets will be applied by Argo CD"
    return
  fi

  log "Applying generated remote secrets directly to ${context}"
  kubectl --context "${context}" apply -f "$(remote_secret_dir "${cluster}")" >/dev/null
}

apply_remote_secret_manifests east
apply_remote_secret_manifests west

log "Re-seeding GitOps with Istio and Kiali remote secrets"
"${ROOT_DIR}/infra/bootstrap/35-seed-gitops.sh"
