#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../infra/lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

cd "${ROOT_DIR}"

require_cmd kubectl
require_cmd openssl
require_cmd python3

extract_secret_data() {
  local file="$1"
  local key="$2"
  local output="$3"

  python3 - "${file}" "${key}" >"${output}" <<'PY'
import base64
import sys

path = sys.argv[1]
key = sys.argv[2]
needle = f"  {key}:"
with open(path, encoding="utf-8") as handle:
    for line in handle:
        if line.startswith(needle):
            value = line.split(":", 1)[1].strip()
            sys.stdout.buffer.write(base64.b64decode(value))
            sys.exit(0)
sys.stderr.write(f"missing key {key} in {path}\n")
sys.exit(1)
PY
}

make up

kubectl --context kind-mgmt -n "${GITEA_NAMESPACE}" wait \
  --for=condition=Available \
  deployment/gitea \
  --timeout=180s

clone_pod="phase02-git-clone"
kubectl --context kind-mgmt delete pod "${clone_pod}" --ignore-not-found=true --wait=true >/dev/null

kubectl --context kind-mgmt run "${clone_pod}" \
  --restart=Never \
  --image="${GIT_CLIENT_IMAGE}" \
  --command -- sh -c \
  "git clone http://gitea.local/${GITEA_OWNER}/${GITEA_REPO} /tmp/gitops >/dev/null && test -f /tmp/gitops/platform/certs/root/mesh-root-ca.yaml && git -C /tmp/gitops rev-parse --is-inside-work-tree"

for _ in {1..60}; do
  phase="$(kubectl --context kind-mgmt get pod "${clone_pod}" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  case "${phase}" in
    Succeeded)
      break
      ;;
    Failed)
      kubectl --context kind-mgmt logs "${clone_pod}" || true
      printf 'FAIL in-cluster git clone pod failed\n' >&2
      exit 1
      ;;
  esac
  sleep 1
done

if [[ "${phase}" != "Succeeded" ]]; then
  kubectl --context kind-mgmt logs "${clone_pod}" || true
  printf 'FAIL in-cluster git clone pod timed out with phase: %s\n' "${phase}" >&2
  exit 1
fi

kubectl --context kind-mgmt logs "${clone_pod}"
kubectl --context kind-mgmt delete pod "${clone_pod}" --wait=true >/dev/null

printf 'PASS cloned http://gitea.local/%s/%s from inside kind-mgmt\n' "${GITEA_OWNER}" "${GITEA_REPO}"

tmp_dir="$(mktemp -d -t mesh-loop-phase02-certs.XXXXXX)"
trap 'rm -rf "${tmp_dir}"' EXIT

extract_secret_data "gitops/platform/certs/root/mesh-root-ca.yaml" "tls.crt" "${tmp_dir}/root.crt"
extract_secret_data "gitops/platform/certs/intermediates/east-cacerts.yaml" "ca-cert.pem" "${tmp_dir}/east.crt"
extract_secret_data "gitops/platform/certs/intermediates/east-cacerts.yaml" "ca-key.pem" "${tmp_dir}/east.key"

openssl genrsa -out "${tmp_dir}/test.key" 2048 >/dev/null 2>&1
openssl req -new \
  -key "${tmp_dir}/test.key" \
  -out "${tmp_dir}/test.csr" \
  -subj "/CN=phase02.mesh-loop.test/O=mesh-loop demo" >/dev/null 2>&1
openssl x509 -req \
  -in "${tmp_dir}/test.csr" \
  -CA "${tmp_dir}/east.crt" \
  -CAkey "${tmp_dir}/east.key" \
  -CAcreateserial \
  -out "${tmp_dir}/test.crt" \
  -days 7 \
  -sha256 >/dev/null 2>&1

openssl verify \
  -CAfile "${tmp_dir}/root.crt" \
  -untrusted "${tmp_dir}/east.crt" \
  "${tmp_dir}/test.crt"

printf 'PASS test certificate signed by east intermediate validates against root CA\n'
printf 'PASS phase02 gitea-root-ca acceptance\n'
