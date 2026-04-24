# ADR 0002: Portal Web Static Nginx Deployment

## Status

Accepted.

## Context

The PRD prescribes a React, Vite, Tailwind, and shadcn/ui-style portal frontend
with no external services. The frontend must call the FastAPI backend running
inside the local `mgmt` cluster.

## Decision

Build the React SPA into static assets and serve it from a pinned Nginx image
deployed by Argo CD in the `portal` namespace. Configure Nginx to proxy
`/api/*` to `portal-api.portal.svc.cluster.local`.

## Consequences

The browser uses one local origin for UI and API calls, so no CORS policy is
needed. The frontend remains lightweight and GitOps-managed. Local development
can still use Vite's proxy against a port-forwarded backend.
