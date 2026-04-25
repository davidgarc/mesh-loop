# 0003: Portal-Owned Mesh Policies

## Status

Accepted

## Context

Phase 9 needs a request flow that produces auditable GitOps changes and can be
replayed during a local demo. Istio `AuthorizationPolicy` resources are the
visible artifact of approval and revocation.

## Decision

The portal owns generated grants under
`gitops/mesh-policies/<callee-cluster>/<callee-app>/from-<caller>.yaml`.
Approval writes the file through the Gitea contents API; revocation deletes the
same file. The `mesh-loop-policies` ApplicationSet reconciles and prunes those
directories.

Baseline default-deny policies live in the same tree for `pricing` so the demo
can prove traffic is blocked before approval and blocked again after
revocation.

## Consequences

- Grant state is reviewable in Git and converges through Argo CD instead of
  direct Kubernetes writes.
- Rerunning `make up` force-seeds the runtime Git repo from local `gitops/`,
  removing stale generated grants from prior demos.
- Current grants enforce ambient L4 identity and port. Requested HTTP path is
  captured as metadata until a waypoint/L7 policy layer is added.
