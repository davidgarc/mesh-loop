#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../demos/authz/common.sh
source "${ROOT_DIR}/demos/authz/common.sh"

cd "${ROOT_DIR}"

token_pf_pid=""
token_pf_log=""

cleanup_phase13() {
  if [[ -n "${token_pf_pid}" ]]; then
    kill "${token_pf_pid}" >/dev/null 2>&1 || true
    wait "${token_pf_pid}" 2>/dev/null || true
  fi
  rm -f "${token_pf_log:-}"
}
trap cleanup_phase13 EXIT

(cd apps/token-issuer && GOCACHE="${GOCACHE:-/private/tmp/mesh-loop-go-cache}" go test ./...)
pass "token issuer Go tests/build pass"

if [[ "${MESH_LOOP_SKIP_UP:-0}" != "1" ]]; then
  make up
fi

wait_for_app app-east-authz-system
wait_for_app app-west-authz-system

token_pf_log="$(mktemp -t mesh-loop-phase13-token.XXXXXX.log)"
token_pf_pid="$(start_token_issuer_port_forward "${token_pf_log}")"
wait_for_token_issuer

jwks="$(curl -fsS "http://127.0.0.1:${TOKEN_ISSUER_PORT}/.well-known/jwks.json")"
python3 -c 'import json,sys; payload=json.loads(sys.argv[1]); assert payload["keys"][0]["kid"] == "mesh-loop-demo-key"' "${jwks}"
pass "JWKS exposes the active demo signing key"

for profile in user github-actions; do
  for fixture in valid expired not-yet-valid wrong-issuer wrong-audience wrong-signature; do
    response="$(curl -fsS "http://127.0.0.1:${TOKEN_ISSUER_PORT}/token?profile=${profile}&fixture=${fixture}")"
    python3 -c 'import json,sys; payload=json.loads(sys.argv[1]); assert payload["token"].count(".") == 2; assert payload["claims"]' "${response}"
  done
done
pass "common positive and negative token fixtures are minted"

for fixture in missing-edge-scope missing-downstream-scope wrong-tenant; do
  response="$(curl -fsS "http://127.0.0.1:${TOKEN_ISSUER_PORT}/token?profile=user&fixture=${fixture}")"
  python3 -c 'import json,sys; assert json.loads(sys.argv[1])["profile"] in {"user", "mesh-loop-user-idp"}' "${response}"
done
pass "Phase 14 user-token fixtures are minted"

for fixture in wrong-repository-owner wrong-repository wrong-ref wrong-environment missing-machine-scope; do
  response="$(curl -fsS "http://127.0.0.1:${TOKEN_ISSUER_PORT}/token?profile=github-actions&fixture=${fixture}")"
  python3 -c 'import json,sys; assert "repository" in json.loads(sys.argv[1])["claims"]' "${response}"
done
pass "Phase 15 GitHub Actions-like fixtures are minted"

rg -F "forward_token" apps/checkout/main.go >/dev/null ||
  fail "checkout does not support dropped-token propagation tests"
pass "checkout can intentionally forward or drop bearer tokens"

pass "phase13 local token issuer and tokenized clients"
