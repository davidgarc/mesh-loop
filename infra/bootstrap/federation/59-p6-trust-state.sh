#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

mode="${1:-}"
case "${mode}" in
  remove | bind) ;;
  *) federation_die 'usage: 59-p6-trust-state.sh remove|bind' ;;
esac

for command_name in curl git jq kubectl yq; do
  federation_require_cmd "${command_name}"
done
federation_ensure_docker_running
worktree="$(federation_gitops_worktree)"
[[ -d "${worktree}/.git" ]] || federation_die 'runtime Git is absent; run federation-management-gitops first'

pf_log="$(mktemp "${TMPDIR:-/tmp}/mesh-loop-federation-gitea.log.XXXXXX")"
pf_pid="$(federation_gitops_start_port_forward "${pf_log}")"
cleanup() {
  kill "${pf_pid}" >/dev/null 2>&1 || true
  rm -f -- "${pf_log}"
}
trap cleanup EXIT
federation_gitops_wait_for_gitea || federation_die 'target runtime Git did not become reachable'
federation_git -C "${worktree}" diff --quiet || federation_die 'runtime Git worktree has unstaged drift'
federation_git -C "${worktree}" diff --cached --quiet || federation_die 'runtime Git worktree has staged drift'
federation_git -C "${worktree}" pull --ff-only origin main >/dev/null

evidence_dir="$(federation_state_dir)/evidence"
trusted_revision_file="${evidence_dir}/p6-trusted-config-revision"
mkdir -p "${evidence_dir}"
chmod 0700 "${evidence_dir}"

mesh_config_path() {
  printf 'clusters/%s/10-p4-mesh-config.yaml\n' "$1"
}

foreign_binding_count() {
  local file="$1"
  yq eval '.data.mesh | from_yaml | .caCertificates // [] | length' "${file}"
}

case "${mode}" in
  remove)
    current_revision="$(federation_gitops_current_revision)"
    for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
      path="$(mesh_config_path "${cluster}")"
      [[ "$(foreign_binding_count "${worktree}/${path}")" == '1' ]] || \
        federation_die "${cluster} does not have exactly one bound foreign root before removal"
    done
    printf '%s\n' "${current_revision}" >"${trusted_revision_file}"
    chmod 0600 "${trusted_revision_file}"
    for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
      path="$(mesh_config_path "${cluster}")"
      yq eval -i '.data.mesh = ((.data.mesh | from_yaml | del(.caCertificates)) | to_yaml)' \
        "${worktree}/${path}"
    done
    message='p6 trust removed: retain routes and B02 policy but remove both foreign-root bindings'
    ;;
  bind)
    [[ -s "${trusted_revision_file}" ]] || federation_die 'no trusted P6 source revision is recorded; run remove first'
    trusted_revision="$(<"${trusted_revision_file}")"
    [[ "${trusted_revision}" =~ ^[0-9a-f]{40}$ ]] || federation_die 'recorded trusted revision is invalid'
    for cluster in "${FEDERATION_WORKLOAD_CLUSTERS[@]}"; do
      path="$(mesh_config_path "${cluster}")"
      federation_git -C "${worktree}" show "${trusted_revision}:${path}" >"${worktree}/${path}"
      [[ "$(foreign_binding_count "${worktree}/${path}")" == '1' ]] || \
        federation_die "${cluster} trusted source does not contain exactly one foreign-root binding"
    done
    message='p6 trust rebound: restore the exact accepted bilateral public-root bindings'
    ;;
esac

started="$(date +%s)"
revision="$(federation_gitops_commit_push "${message}")"
federation_gitops_wait_revision "${revision}" || \
  federation_die "Argo CD did not reconcile all four Applications to ${revision}"

# Fresh source-side connections are mandatory after trust changes. Recycle only
# B01 callers; destination workloads and B02-owned policy are left untouched.
for cluster in b01-a b01-b; do
  context="kind-${cluster}"
  kubectl --context "${context}" -n checkout rollout restart deployment/checkout-client >/dev/null
  kubectl --context "${context}" -n checkout rollout restart deployment/checkout-sibling-client >/dev/null
  kubectl --context "${context}" -n checkout-wrong rollout restart deployment/checkout-wrong-client >/dev/null
  kubectl --context "${context}" -n checkout rollout status deployment/checkout-client --timeout=240s >/dev/null
  kubectl --context "${context}" -n checkout rollout status deployment/checkout-sibling-client --timeout=240s >/dev/null
  kubectl --context "${context}" -n checkout-wrong rollout status deployment/checkout-wrong-client --timeout=240s >/dev/null
done

finished="$(date +%s)"
printf '%s\t%s\t%s\t%s\t%s\n' \
  "${mode}" "${revision}" "${started}" "${finished}" "$((finished - started))" \
  >>"${evidence_dir}/p6-trust-sequence.tsv"
chmod 0600 "${evidence_dir}/p6-trust-sequence.tsv"
federation_log "P6 trust ${mode} reconciled at ${revision} after $((finished - started))s"
