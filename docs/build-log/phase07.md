# Phase 07 Build Log

## What Changed

- Added the Python 3.12 FastAPI portal backend with SQLAlchemy, SQLite,
  Pydantic schemas, Gitea HTTP client, app onboarding templates, catalog
  routes, and initial access-request routes.
- Added a GitOps-managed `portal-api` Application on `mgmt`.
- Added `infra/bootstrap/57-portal-api.sh` to build/load
  `mesh-loop/portal-api:0.1.0` and generate a demo-only Gitea PAT into the
  `portal/portal-gitea-token` Secret.
- Added `make acceptance-phase07`.

## Surprises

- The portal needs its Gitea token before Argo CD starts the backend pod, so
  the token is seeded imperatively during bootstrap while the deployment itself
  remains GitOps-managed.
- Re-running acceptance must be idempotent: if the generated YAML is unchanged,
  the Gitea client returns the existing file SHA instead of forcing an empty
  commit.

## Deviations

- Phase 7 reports catalog status from portal metadata, not live Argo CD state.
  Live sync polling is deferred to the frontend/onboarding-status work because
  Phase 7 acceptance only requires commit and list behavior.

## Acceptance

- Run `make acceptance-phase07`.
