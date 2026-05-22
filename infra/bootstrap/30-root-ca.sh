#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_cmd openssl

CERTS_DIR="${ROOT_DIR}/gitops/platform/certs"
ROOT_SECRET="${CERTS_DIR}/root/mesh-root-ca.yaml"
EAST_SECRET="${CERTS_DIR}/intermediates/east-cacerts.yaml"
WEST_SECRET="${CERTS_DIR}/intermediates/west-cacerts.yaml"

sync_cluster_secret_paths() {
  mkdir -p "${ROOT_DIR}/gitops/platform/east/cacerts" "${ROOT_DIR}/gitops/platform/west/cacerts"
  sync_cluster_secret_path "${EAST_SECRET}" "${ROOT_DIR}/gitops/platform/east/cacerts/cacerts.yaml"
  sync_cluster_secret_path "${WEST_SECRET}" "${ROOT_DIR}/gitops/platform/west/cacerts/cacerts.yaml"
}

sync_cluster_secret_path() {
  local source="$1"
  local destination="$2"

  if [[ -f "${destination}" && ! -w "${destination}" ]]; then
    log "Keeping existing non-writable generated CA manifest ${destination}"
    return 0
  fi
  cp "${source}" "${destination}"
}

if [[ -f "${ROOT_SECRET}" && -f "${EAST_SECRET}" && -f "${WEST_SECRET}" ]]; then
  log "Demo CA Secret manifests already exist"
  sync_cluster_secret_paths
  exit 0
fi

work_dir="${ROOT_DIR}/infra/certs/work"
rm -rf "${work_dir}"
mkdir -p "${work_dir}" "${CERTS_DIR}/root" "${CERTS_DIR}/intermediates"

b64() {
  base64 <"$1" | tr -d '\n'
}

cat >"${work_dir}/root.cnf" <<'EOF'
[ req ]
distinguished_name = dn
prompt = no
x509_extensions = v3_ca

[ dn ]
CN = mesh-loop-root-ca
O = mesh-loop demo

[ v3_ca ]
basicConstraints = critical, CA:true, pathlen:1
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
EOF

cat >"${work_dir}/intermediate.cnf" <<'EOF'
[ v3_intermediate_ca ]
basicConstraints = critical, CA:true, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
EOF

log "Generating demo-only mesh root CA"
openssl genrsa -out "${work_dir}/root.key" 4096 >/dev/null 2>&1
openssl req -x509 -new -nodes \
  -key "${work_dir}/root.key" \
  -sha256 \
  -days 3650 \
  -out "${work_dir}/root.crt" \
  -config "${work_dir}/root.cnf" \
  -extensions v3_ca >/dev/null 2>&1

for cluster in east west; do
  log "Generating demo-only ${cluster} intermediate CA"
  openssl genrsa -out "${work_dir}/${cluster}.key" 4096 >/dev/null 2>&1
  openssl req -new \
    -key "${work_dir}/${cluster}.key" \
    -out "${work_dir}/${cluster}.csr" \
    -subj "/CN=mesh-loop-${cluster}-intermediate-ca/O=mesh-loop demo" >/dev/null 2>&1
  openssl x509 -req \
    -in "${work_dir}/${cluster}.csr" \
    -CA "${work_dir}/root.crt" \
    -CAkey "${work_dir}/root.key" \
    -CAcreateserial \
    -out "${work_dir}/${cluster}.crt" \
    -days 1825 \
    -sha256 \
    -extfile "${work_dir}/intermediate.cnf" \
    -extensions v3_intermediate_ca >/dev/null 2>&1
  cat "${work_dir}/${cluster}.crt" "${work_dir}/root.crt" >"${work_dir}/${cluster}-chain.crt"
done

cat >"${ROOT_SECRET}" <<YAML
apiVersion: v1
kind: Secret
metadata:
  name: mesh-root-ca
  namespace: cert-manager
  labels:
    app.kubernetes.io/part-of: mesh-loop
  annotations:
    mesh-loop.dev/demo-secret: "true"
    mesh-loop.dev/warning: "Demo-only root CA material. Do not use in production."
type: kubernetes.io/tls
data:
  tls.crt: $(b64 "${work_dir}/root.crt")
  tls.key: $(b64 "${work_dir}/root.key")
YAML

for cluster in east west; do
  cat >"${CERTS_DIR}/intermediates/${cluster}-cacerts.yaml" <<YAML
apiVersion: v1
kind: Secret
metadata:
  name: cacerts
  namespace: istio-system
  labels:
    app.kubernetes.io/part-of: mesh-loop
    mesh-loop.dev/cluster: ${cluster}
  annotations:
    mesh-loop.dev/demo-secret: "true"
    mesh-loop.dev/warning: "Demo-only Istio CA material. Do not use in production."
type: Opaque
data:
  ca-cert.pem: $(b64 "${work_dir}/${cluster}.crt")
  ca-key.pem: $(b64 "${work_dir}/${cluster}.key")
  root-cert.pem: $(b64 "${work_dir}/root.crt")
  cert-chain.pem: $(b64 "${work_dir}/${cluster}-chain.crt")
YAML
done

rm -rf "${work_dir}"
sync_cluster_secret_paths
log "Demo CA Secret manifests written under gitops/platform/certs"
