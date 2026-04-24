# ADR 0001: FastAPI Portal Backend

## Status

Accepted.

## Context

The PRD prescribes a Python 3.12 portal backend with FastAPI, SQLite,
SQLAlchemy, Pydantic, and `uv`. The backend must run locally on `mgmt`, use no
external services, and commit generated manifests to the local Gitea runtime
repo.

## Decision

Use FastAPI for the portal API and deploy it as a single GitOps-managed pod in
the `portal` namespace. Store metadata in SQLite on a PVC. Generate a
demo-only Gitea PAT during bootstrap and inject it through a Kubernetes Secret
rather than committing credentials to Git.

## Consequences

The backend is simple to run and reset for a local demo. The token bootstrap is
imperative, but scoped to secret seeding; all visible application runtime
objects remain reconciled by Argo CD.
