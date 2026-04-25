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
mesh-policy ApplicationSet.

## Consequences

- The demo preserves the GitOps narrative instead of applying route state
  directly with `kubectl`.
- Traffic-shift presets live beside default-deny and access-grant policies,
  making the pricing policy surface easy to inspect in one tree.
- `make up` reseeds runtime Git from the source tree, so demo-applied presets
  are intentionally disposable runtime state.
