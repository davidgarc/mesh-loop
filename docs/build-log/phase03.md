# Phase 03 Build Log

## What Changed

- Added pinned Argo CD `v3.3.7` bootstrap on the `mgmt` cluster.
- Added cluster-registration bootstrap for `east` and `west` using Argo CD
  cluster Secret registration.
- Added the root app-of-apps in `gitops/argocd/root-app.yaml`.
- Added the `mesh-loop` AppProject and three ApplicationSets for future
  platform, app, and mesh-policy reconciliation.
- Added Phase 3 acceptance coverage for Argo CD readiness, cluster secrets,
  root app sync/health, and the no-child-app scene-zero state.

## Surprises

- The Argo CD `applicationsets.argoproj.io` CRD is too large for client-side
  apply annotations. Bootstrap uses server-side apply with force-conflicts for
  the pinned upstream install manifest.
- Argo CD directory sources are not recursive by default. The root app enables
  recursive directory sync so it also applies manifests under `argocd/appsets/`.
- macOS ships an older Bash without `mapfile`; the acceptance test uses
  portable command substitution instead.

## Deviations

- The workload cluster API servers are registered by Docker-network IP. To let
  Argo CD pods on `mgmt` reach those API servers, the `mgmt` Kind node
  containers are attached to the `mesh-east` and `mesh-west` Docker networks.
  This is management-plane API reachability only; cross-cluster workload
  traffic remains out of scope until the mesh phase.

## Acceptance

- `tests/acceptance/phase03.sh` verifies Argo CD is running, `east` and `west`
  are registered, `mesh-loop-root` is `Synced` and `Healthy`, and no child
  Applications exist yet.
- Final acceptance passed against an existing Phase 2 environment after
  partial-install recovery.
