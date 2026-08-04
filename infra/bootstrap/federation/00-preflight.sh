#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=common.sh
source "${ROOT_DIR}/infra/bootstrap/federation/common.sh"

federation_require_runtime_cmds
federation_ensure_docker_running

kind_version="$(kind version 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i ~ /^v[0-9]+\./) {print $i; exit}}')"
[[ "${kind_version}" == "${FEDERATION_KIND_VERSION}" ]] || \
  federation_die "Kind ${kind_version:-unknown} is installed; target pin is ${FEDERATION_KIND_VERSION}"

docker_cpus="$(docker info --format '{{.NCPU}}')"
docker_memory="$(docker info --format '{{.MemTotal}}')"
(( docker_cpus >= 4 )) || federation_die "Docker exposes ${docker_cpus} CPUs; federation target requires at least 4"
(( docker_memory >= 7516192768 )) || federation_die "Docker memory is below the 7 GiB federation floor"

federation_log "Pinned versions: Kind ${FEDERATION_KIND_VERSION}; Kubernetes ${FEDERATION_KUBERNETES_VERSION}; Istio ${FEDERATION_ISTIO_VERSION}; Gateway API ${FEDERATION_GATEWAY_API_VERSION}; MetalLB ${FEDERATION_METALLB_VERSION}; Argo CD ${FEDERATION_ARGOCD_VERSION}"
federation_log 'Current Kind inventory:'
kind get clusters 2>/dev/null | sort | sed 's/^/  /' || true
federation_log 'Current federation-network inventory:'
docker network ls --format '{{.Name}}' | grep '^mesh-loop-federation-' | sort | sed 's/^/  /' || true

if federation_kind_cluster_exists mgmt && ! federation_target_cluster_owned mgmt; then
  federation_die 'mgmt exists without the federation network marker; remove the conflicting retired-demo instance before target startup'
fi

while IFS= read -r cluster; do
  [[ -n "${cluster}" ]] || continue
  if federation_is_target_cluster "${cluster}"; then
    continue
  fi
  case "${cluster}" in
    east | west)
      federation_log "Ignoring retained retired-demo cluster ${cluster}; it is outside target acceptance"
      ;;
    *)
      federation_die "unexpected non-target Kind cluster ${cluster}; only retained retired-demo east/west are tolerated"
      ;;
  esac
done < <(kind get clusters 2>/dev/null)

target_count=0
for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  if federation_kind_cluster_exists "${cluster}"; then
    target_count=$((target_count + 1))
  fi
done

if (( target_count == 0 )); then
  for cluster in "${FEDERATION_CLUSTERS[@]}"; do
    network="$(federation_cluster_network "${cluster}")"
    if federation_docker_network_exists "${network}"; then
      federation_die "stale target network ${network} exists without a complete target; run federation-down"
    fi
  done
  federation_log 'Preflight passed: clean target start; retained retired-demo east/west, if present, are out of scope'
  exit 0
fi

(( target_count == ${#FEDERATION_CLUSTERS[@]} )) || \
  federation_die "partial target detected (${target_count}/${#FEDERATION_CLUSTERS[@]} clusters); run federation-down before retrying"

for cluster in "${FEDERATION_CLUSTERS[@]}"; do
  federation_target_cluster_conforms "${cluster}" || \
    federation_die "target cluster ${cluster} is stale or does not match its pinned image/network; run federation-down"
done

while IFS= read -r network; do
  [[ -n "${network}" ]] || continue
  expected=0
  for cluster in "${FEDERATION_CLUSTERS[@]}"; do
    if [[ "${network}" == "$(federation_cluster_network "${cluster}")" ]]; then
      expected=1
      break
    fi
  done
  (( expected == 1 )) || federation_die "unexpected target-prefixed Docker network ${network}"
done < <(docker network ls --format '{{.Name}}' | grep '^mesh-loop-federation-' || true)

federation_log 'Preflight passed: the complete existing target conforms and is safe to resume'
