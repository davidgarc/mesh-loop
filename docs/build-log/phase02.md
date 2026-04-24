# Phase 02 Build Log

## What Changed

- Added a pinned Gitea deployment on the `mgmt` cluster using
  `gitea/gitea:1.26.0`.
- Added a `gitea.local` in-cluster alias through a `local/gitea` ExternalName
  service, so pods can clone `http://gitea.local/mesh/gitops`.
- Added bootstrap for a demo admin user and public `mesh/gitops` repo through
  the Gitea HTTP API.
- Added demo-only root CA and east/west intermediate CA Secret manifests under
  `gitops/platform/certs/`.
- Added Git seeding from the local `gitops/` tree into Gitea.

## Surprises

- Gitea does not allow a user and organization to share the same path. The demo
  admin is `mesh`, so `mesh/gitops` is a user-owned repo rather than an org-owned
  repo.
- Gitea refuses to run CLI commands as root. The bootstrap executes Gitea admin
  commands as the container's `git` user.

## Deviations

- The PRD mentions sealing the root CA Secret for realism. Phase 2 stores
  clearly marked demo-only Secret YAML directly so later phases can consume the
  material without introducing a sealed-secrets controller ahead of the PRD
  platform phase.

## Acceptance

- `tests/acceptance/phase02.sh` clones the seeded repo from inside `mgmt`.
- The acceptance test signs a temporary leaf certificate with the east
  intermediate and validates it against the generated root CA.
- A warm rerun passed after partial-failure recovery. The first deterministic
  seed rerun force-updated the earlier timestamped bootstrap commit; future
  reruns use a fixed author/committer date for stable commit IDs when the tree
  is unchanged.
