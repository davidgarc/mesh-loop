# Phase 06 Build Log

## What Changed

- Added small Go sample apps for `checkout`, `pricing`, and `inventory`.
- Added a bootstrap step that builds pinned local images
  `mesh-loop/<app>:0.1.0` and loads them into the Kind clusters before Argo CD
  applies app manifests.
- Added GitOps app manifests:
  `checkout` on `east`; `pricing` and `inventory` on both `east` and `west`.
- Updated the apps ApplicationSet to include the cluster name in child
  Application names so apps with the same name can exist in both clusters.
- Added `make acceptance-phase06`.

## Surprises

- The existing apps ApplicationSet used only the app directory basename for the
  Argo CD Application name. Phase 6 needs duplicate app names across clusters,
  so the generated name had to become `app-<cluster>-<app>`.
- `checkout` is tested through its MetalLB IP from a pod on `mgmt`, not from
  the host, because Docker Desktop host routing to Kind bridge networks is not
  portable.

## Deviations

- The sample images are built during bootstrap and loaded into Kind directly.
  The runtime Kubernetes state remains GitOps-managed; image publication to a
  registry is deferred until the portal/image workflow exists.

## Acceptance

- Run `make acceptance-phase06`.
