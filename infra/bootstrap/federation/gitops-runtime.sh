#!/usr/bin/env bash

FEDERATION_GITEA_USER='mesh'
FEDERATION_GITEA_OWNER='mesh'
FEDERATION_GITEA_REPO='federation'
FEDERATION_GITEA_PORT='20081'
FEDERATION_GITEA_NAMESPACE='mesh-git'
FEDERATION_ARGOCD_NAMESPACE='argocd'
FEDERATION_ARGOCD_APPS=(federation-b01-a federation-b01-b federation-b02-a federation-b02-b)

federation_gitops_dir() {
  printf '%s/runtime-git\n' "$(federation_state_dir)"
}

federation_gitops_worktree() {
  printf '%s/worktree\n' "$(federation_gitops_dir)"
}

federation_gitops_password_file() {
  printf '%s/credentials/gitea-admin-password\n' "$(federation_state_dir)"
}

federation_gitops_netrc_file() {
  printf '%s/credentials/gitea.netrc\n' "$(federation_state_dir)"
}

federation_gitops_credentials_file() {
  printf '%s/credentials/git-credentials\n' "$(federation_state_dir)"
}

federation_gitops_prepare_credentials() {
  local credentials_dir
  local password_file
  local password
  credentials_dir="$(federation_state_dir)/credentials"
  password_file="$(federation_gitops_password_file)"
  mkdir -p "${credentials_dir}"
  chmod 0700 "$(federation_state_dir)" "${credentials_dir}"
  if [[ ! -s "${password_file}" ]]; then
    openssl rand -hex 24 >"${password_file}"
  fi
  chmod 0600 "${password_file}"
  password="$(<"${password_file}")"
  printf 'machine 127.0.0.1 login %s password %s\n' "${FEDERATION_GITEA_USER}" "${password}" \
    >"$(federation_gitops_netrc_file)"
  printf 'http://%s:%s@127.0.0.1:%s\n' \
    "${FEDERATION_GITEA_USER}" "${password}" "${FEDERATION_GITEA_PORT}" \
    >"$(federation_gitops_credentials_file)"
  chmod 0600 "$(federation_gitops_netrc_file)" "$(federation_gitops_credentials_file)"
}

federation_gitops_start_port_forward() {
  local log_file="$1"
  kubectl --context kind-mgmt -n "${FEDERATION_GITEA_NAMESPACE}" port-forward \
    svc/federation-gitea "${FEDERATION_GITEA_PORT}:80" >"${log_file}" 2>&1 &
  printf '%s\n' "$!"
}

federation_gitops_wait_for_gitea() {
  for _ in $(seq 1 120); do
    if curl --silent --fail --connect-timeout 2 --max-time 5 \
      "http://127.0.0.1:${FEDERATION_GITEA_PORT}/api/healthz" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

federation_gitops_remote_url() {
  printf 'http://%s@127.0.0.1:%s/%s/%s.git\n' \
    "${FEDERATION_GITEA_USER}" "${FEDERATION_GITEA_PORT}" \
    "${FEDERATION_GITEA_OWNER}" "${FEDERATION_GITEA_REPO}"
}

federation_git() {
  GIT_TERMINAL_PROMPT=0 git \
    -c "credential.helper=store --file=$(federation_gitops_credentials_file)" \
    -c http.lowSpeedLimit=1 \
    -c http.lowSpeedTime=10 \
    "$@"
}

federation_gitops_current_revision() {
  federation_git -C "$(federation_gitops_worktree)" rev-parse HEAD
}

federation_gitops_remote_revision() {
  federation_git -C "$(federation_gitops_worktree)" \
    ls-remote --heads origin refs/heads/main 2>/dev/null | \
    awk '$2 == "refs/heads/main" {print $1}'
}

federation_gitops_refresh_worktree() {
  local attempts="${1:-30}"
  local fetched_revision=''
  local local_revision
  local remote_revision=''
  local worktree
  worktree="$(federation_gitops_worktree)"
  [[ -d "${worktree}/.git" ]] || {
    federation_log 'Runtime Git worktree is absent during refresh' >&2
    return 1
  }
  [[ -z "$(git -C "${worktree}" status --porcelain --untracked-files=all)" ]] || {
    federation_log 'Runtime Git worktree is dirty during refresh' >&2
    return 1
  }
  local_revision="$(git -C "${worktree}" rev-parse HEAD)"
  for _ in $(seq 1 "${attempts}"); do
    if federation_git -C "${worktree}" fetch --no-tags origin \
      refs/heads/main:refs/remotes/origin/main >/dev/null 2>&1; then
      fetched_revision="$(git -C "${worktree}" rev-parse refs/remotes/origin/main 2>/dev/null || true)"
      remote_revision="$(federation_gitops_remote_revision || true)"
      if [[ "${remote_revision}" =~ ^[0-9a-f]{40}$ && \
        "${fetched_revision}" == "${remote_revision}" ]]; then
        break
      fi
    fi
    sleep 2
  done
  [[ "${remote_revision}" =~ ^[0-9a-f]{40}$ && \
    "${fetched_revision}" == "${remote_revision}" ]] || {
    federation_log 'Runtime Git fetch did not converge with remote main' >&2
    return 1
  }
  git -C "${worktree}" merge-base --is-ancestor "${local_revision}" "${remote_revision}" || {
    federation_log 'Runtime Git remote main is not a fast-forward of the clean host worktree' >&2
    return 1
  }
  git -C "${worktree}" merge --ff-only "${remote_revision}" >/dev/null || return 1
  [[ "$(git -C "${worktree}" rev-parse HEAD)" == "${remote_revision}" ]] || return 1
  [[ -z "$(git -C "${worktree}" status --porcelain --untracked-files=all)" ]] || return 1
  printf '%s\n' "${remote_revision}"
}

federation_gitops_publish_revision() {
  local expected="$1"
  local attempts="${2:-30}"
  local remote_revision=''
  local worktree
  worktree="$(federation_gitops_worktree)"
  for _ in $(seq 1 "${attempts}"); do
    if federation_git -C "${worktree}" push origin main >/dev/null 2>&1; then
      remote_revision="$(
        federation_git -C "${worktree}" ls-remote --heads origin refs/heads/main 2>/dev/null | \
          awk '$2 == "refs/heads/main" {print $1}' || true
      )"
      [[ "${remote_revision}" == "${expected}" ]] && return 0
    fi
    sleep 2
  done
  federation_log "Runtime Git main did not publish exact revision ${expected}" >&2
  return 1
}

federation_gitops_commit_push() {
  local message="$1"
  local changed='false'
  local worktree
  local revision
  worktree="$(federation_gitops_worktree)"
  federation_git -C "${worktree}" add --all
  if federation_git -C "${worktree}" diff --cached --quiet; then
    revision="$(federation_git -C "${worktree}" rev-parse HEAD)"
  else
    federation_git -C "${worktree}" commit -m "${message}" >/dev/null
    revision="$(federation_git -C "${worktree}" rev-parse HEAD)"
    changed='true'
  fi
  federation_gitops_publish_revision "${revision}" || return 1
  if [[ "${changed}" == 'true' ]]; then
    federation_log "Runtime Git advanced to ${revision}: ${message}" >&2
  else
    federation_log "Runtime Git already matches requested state at ${revision}" >&2
  fi
  printf '%s\n' "${revision}"
}

federation_gitops_wait_revision() {
  local expected="$1"
  local attempts="${2:-180}"
  local app
  local json
  local current
  local sync
  local health
  for _ in $(seq 1 "${attempts}"); do
    all_ready='true'
    for app in "${FEDERATION_ARGOCD_APPS[@]}"; do
      kubectl --context kind-mgmt -n "${FEDERATION_ARGOCD_NAMESPACE}" annotate application "${app}" \
        argocd.argoproj.io/refresh=hard --overwrite >/dev/null 2>&1 || true
      json="$(kubectl --context kind-mgmt -n "${FEDERATION_ARGOCD_NAMESPACE}" get application "${app}" -o json 2>/dev/null || true)"
      current="$(jq -r '.status.sync.revision // ""' <<<"${json}" 2>/dev/null || true)"
      sync="$(jq -r '.status.sync.status // ""' <<<"${json}" 2>/dev/null || true)"
      health="$(jq -r '.status.health.status // ""' <<<"${json}" 2>/dev/null || true)"
      if [[ "${current}" != "${expected}" || "${sync}" != 'Synced' || "${health}" != 'Healthy' ]]; then
        all_ready='false'
      fi
    done
    [[ "${all_ready}" == 'true' ]] && return 0
    sleep 2
  done
  for app in "${FEDERATION_ARGOCD_APPS[@]}"; do
    kubectl --context kind-mgmt -n "${FEDERATION_ARGOCD_NAMESPACE}" get application "${app}" \
      -o json | jq -r '[.metadata.name, (.status.sync.revision // ""), (.status.sync.status // ""), (.status.health.status // "")] | @tsv' >&2 || true
  done
  return 1
}

federation_gitops_assert_revision() {
  local expected="$1"
  local app
  local json
  for app in "${FEDERATION_ARGOCD_APPS[@]}"; do
    json="$(kubectl --context kind-mgmt -n "${FEDERATION_ARGOCD_NAMESPACE}" get application "${app}" -o json)"
    [[ "$(jq -r '.status.sync.revision' <<<"${json}")" == "${expected}" ]] || return 1
    [[ "$(jq -r '.status.sync.status' <<<"${json}")" == 'Synced' ]] || return 1
    [[ "$(jq -r '.status.health.status' <<<"${json}")" == 'Healthy' ]] || return 1
  done
}
