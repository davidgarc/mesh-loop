# ADR 0004: GitOps Traffic-Shift Presets

## Status

Accepted

## Context

Phase 10 needs demo targets that apply pricing traffic-shift presets while the
project's operating principles keep runtime-visible state in Git. The existing
`mesh-loop-policies` ApplicationSet already watches
`gitops/mesh-policies/<cluster>/<app>/` and reconciles namespaced mesh policy
objects to the workload clusters.

## Decision

`make demo-shift-*` writes generated `HTTPRoute` preset manifests into the
runtime Gitea repo under `mesh-policies/<cluster>/pricing/` using the Gitea
contents API. Argo CD then reconciles those manifests through the existing
mesh-policy ApplicationSet. The route attaches to the canonical `pricing`
Service, which is enrolled to an ambient waypoint, and sends traffic to the
global `pricing-east` and `pricing-west` backend Services with the requested
weights.

## Consequences

- The demo preserves the GitOps narrative instead of applying route state
  directly with `kubectl`.
- Traffic-shift presets live beside default-deny and access-grant policies,
  making the pricing policy surface easy to inspect in one tree.
- Waypoint and cluster-specific backend Services are stable app prerequisites;
  only the weights remain disposable runtime state.
- `make up` reseeds runtime Git from the source tree, so demo-applied presets
  are intentionally disposable runtime state.
