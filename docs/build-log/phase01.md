# Phase 01 Build Log

## What Changed

- Added pinned Kind cluster configs for `mgmt`, `east`, and `west` using
  `kindest/node:v1.31.6`.
- Added idempotent bootstrap scripts for Docker networks, Kind clusters, and
  MetalLB `v0.15.3`.
- Added Makefile wiring for `doctor`, `up`, `status`, `pause`, `resume`,
  `down`, `nuke`, and `acceptance-phase01`.
- Added a Phase 1 acceptance test that verifies all three clusters are live and
  a sample `Service type=LoadBalancer` receives an external IP on each cluster.

## Surprises

- The first acceptance run created the `mgmt` cluster but failed before Kind
  could write `~/.kube/config` because the sandbox blocked kubeconfig writes.
  The bootstrap now exports kubeconfig for existing clusters before waiting on
  readiness, so a partial run is recoverable by rerunning `make up`.

## Deviations

- The MetalLB manifest is fetched from a pinned upstream version URL during
  Phase 1 bootstrap. A later GitOps/platform phase should vendor or otherwise
  mirror runtime manifests if full offline bootstrap is required.

## Acceptance

- `make acceptance-phase01` passed on the first approved run after the
  kubeconfig recovery fix.
- A warm rerun of `make acceptance-phase01` also passed, confirming idempotency
  for existing clusters and MetalLB resources.
