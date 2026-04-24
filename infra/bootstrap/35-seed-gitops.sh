#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../lib/common.sh
source "${ROOT_DIR}/infra/lib/common.sh"

require_phase2_cmds

pf_log="$(mktemp -t mesh-loop-gitea-port-forward.XXXXXX.log)"
pf_pid="$(start_gitea_port_forward "${pf_log}")"
trap 'kill "${pf_pid}" >/dev/null 2>&1 || true; rm -rf "${tmp_dir:-}" "${pf_log}"' EXIT

wait_for_gitea_http

tmp_dir="$(mktemp -d -t mesh-loop-gitops.XXXXXX)"
work_tree="${tmp_dir}/gitops"
mkdir -p "${work_tree}"

log "Copying local gitops tree into temporary seed repo"
tar -C "${ROOT_DIR}/gitops" -cf - . | tar -C "${work_tree}" -xf -

git -C "${work_tree}" init -b main >/dev/null
git -C "${work_tree}" config user.name "mesh-loop bootstrap"
git -C "${work_tree}" config user.email "mesh-loop@example.local"
git -C "${work_tree}" add .
GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" \
GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" \
  git -C "${work_tree}" commit -m "phase-2: seed runtime gitops" >/dev/null

remote_url="$(gitea_git_push_url)"
git -C "${work_tree}" remote add origin "${remote_url}"

log "Pushing gitops tree to local Gitea ${GITEA_OWNER}/${GITEA_REPO}"
git -C "${work_tree}" push --force origin main >/dev/null

log "Seeded http://gitea.local/${GITEA_OWNER}/${GITEA_REPO}"
