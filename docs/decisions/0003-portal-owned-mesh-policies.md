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
revocation. The ztunnel layer admits only the pricing waypoint to pricing pods;
the waypoint layer denies unmatched callers to the `pricing` Service.

## Consequences

- Grant state is reviewable in Git and converges through Argo CD instead of
  direct Kubernetes writes.
- Rerunning `make up` force-seeds the runtime Git repo from local `gitops/`,
  removing stale generated grants from prior demos.
- Current pricing grants enforce caller identity at the pricing Service waypoint
  and keep caller-plus-port enforcement in the ztunnel companion policy. The
  requested HTTP path is captured as metadata.
