#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"
# shellcheck source=gitops-runtime.sh
source "${ROOT_DIR}/infra/bootstrap/federation/gitops-runtime.sh"

mode="${1:-}"
phase="${2:-}"
case "${mode}:${phase}" in
  fixtures:G0 | grant:G1 | revoke:G2 | grant:G3 | revoke:G4 | rollback:ROLLBACK) ;;
  *) federation_die 'usage: 57-p5-gitops-state.sh fixtures G0|grant G1|revoke G2|grant G3|revoke G4|rollback ROLLBACK' ;;
esac

for command_name in curl docker git jq kubectl yq; do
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

p5_root="${ROOT_DIR}/gitops/federation/federation/b01-to-b02"
copy_without_namespace() {
  local source="$1"
  local destination="$2"
  yq eval 'select(.kind != "Namespace")' "${source}" >"${destination}"
}

case "${mode}" in
  fixtures)
    for cluster in b01-a b01-b; do
      copy_without_namespace "${p5_root}/b01-negative-callers/${cluster}.yaml" \
        "${worktree}/clusters/${cluster}/40-p5-negative-callers.yaml"
    done
    for cluster in b02-a b02-b; do
      copy_without_namespace "${p5_root}/b02-negative-destination/${cluster}.yaml" \
        "${worktree}/clusters/${cluster}/40-p5-negative-destination.yaml"
      cp "${p5_root}/b02-authorization/pricing-negative-default-deny.yaml" \
        "${worktree}/clusters/${cluster}/41-p5-negative-default-deny.yaml"
      rm -f -- "${worktree}/clusters/${cluster}/50-p5-pricing-exact-allow.yaml"
    done
    message='p5 G0: reconcile denied fixtures without an exact grant'
    ;;
  grant)
    for cluster in b01-a b01-b; do
      [[ -s "${worktree}/clusters/${cluster}/40-p5-negative-callers.yaml" ]] || \
        federation_die "${cluster} P5 fixture is absent from runtime Git"
    done
    for cluster in b02-a b02-b; do
      [[ -s "${worktree}/clusters/${cluster}/40-p5-negative-destination.yaml" ]] || \
        federation_die "${cluster} P5 destination fixture is absent from runtime Git"
      cp "${p5_root}/b02-authorization/pricing-exact-allow.yaml" \
        "${worktree}/clusters/${cluster}/50-p5-pricing-exact-allow.yaml"
    done
    message="p5 ${phase}: reconcile the exact B01 checkout grant"
    ;;
  revoke)
    for cluster in b02-a b02-b; do
      rm -f -- "${worktree}/clusters/${cluster}/50-p5-pricing-exact-allow.yaml"
    done
    message="p5 ${phase}: revoke only the exact B01 checkout grant"
    ;;
  rollback)
    for cluster in b01-a b01-b; do
      rm -f -- "${worktree}/clusters/${cluster}/40-p5-negative-callers.yaml"
    done
    for cluster in b02-a b02-b; do
      rm -f -- \
        "${worktree}/clusters/${cluster}/40-p5-negative-destination.yaml" \
        "${worktree}/clusters/${cluster}/41-p5-negative-default-deny.yaml" \
        "${worktree}/clusters/${cluster}/50-p5-pricing-exact-allow.yaml"
    done
    message='p5 rollback: prune only P5 fixtures and retain accepted P3/P4 intent'
    ;;
esac

started="$(date +%s)"
revision="$(federation_gitops_commit_push "${message}")"
federation_gitops_wait_revision "${revision}" || \
  federation_die "Argo CD did not reconcile all four Applications to ${revision}"

principal='spiffe://b01.mesh.local/ns/checkout/sa/checkout'
istioctl="$(federation_istioctl)"
if [[ "${mode}" == 'fixtures' || "${mode}" == 'grant' || "${mode}" == 'revoke' ]]; then
  for cluster in b01-a b01-b; do
    kubectl --context "kind-${cluster}" -n checkout rollout status deployment/checkout-sibling-client --timeout=240s >/dev/null
    kubectl --context "kind-${cluster}" -n checkout-wrong rollout status deployment/checkout-wrong-client --timeout=240s >/dev/null
  done
  for cluster in b02-a b02-b; do
    kubectl --context "kind-${cluster}" -n pricing-negative rollout status deployment/pricing-negative --timeout=240s >/dev/null
  done
  for cluster in b02-a b02-b; do
    pricing="$(kubectl --context "kind-${cluster}" -n pricing get pod -l app=pricing -o jsonpath='{.items[0].metadata.name}')"
    converged='false'
    for attempt in $(seq 1 120); do
      listener="$("${istioctl}" --context "kind-${cluster}" proxy-config listener "${pricing}.pricing" --port 15006 -o json 2>/dev/null || true)"
      if [[ "${mode}" == 'grant' ]] && grep -Fq "${principal}" <<<"${listener}"; then
        converged='true'
        break
      fi
      if [[ "${mode}" != 'grant' && -n "${listener}" ]] && ! grep -Fq "${principal}" <<<"${listener}"; then
        converged='true'
        break
      fi
      sleep 2
    done
    [[ "${converged}" == 'true' ]] || federation_die "${cluster} effective P5 RBAC did not converge for ${phase}"
  done
else
  for cluster in b02-a b02-b; do
    [[ "$(kubectl --context "kind-${cluster}" get authorizationpolicy -A -o json | jq -r '[.items[] | .metadata.namespace + "/" + .metadata.name] | sort | join(" ")')" == \
      'pricing/pricing-federation-default-deny' ]] || federation_die "${cluster} P5 rollback did not restore the exact P4 policy inventory"
  done
fi

finished="$(date +%s)"
evidence_dir="$(federation_state_dir)/evidence"
mkdir -p "${evidence_dir}"
chmod 0700 "${evidence_dir}"
printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
  "${phase}" "${mode}" "${revision}" "${started}" "${finished}" "$((finished - started))" \
  >>"${evidence_dir}/p5-gitops-sequence.tsv"
chmod 0600 "${evidence_dir}/p5-gitops-sequence.tsv"
federation_log "P5 ${phase}/${mode} reconciled and effective at runtime Git ${revision} after $((finished - started))s"
