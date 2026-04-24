# Phase 08 Build Log

## What Changed

- Added the React 18 portal frontend with Vite, Tailwind, TanStack Query, local
  shadcn-style UI primitives, Apps, Access Requests, Catalog, and a persona
  switcher.
- Added a status endpoint to the portal API so the UI can poll Argo CD
  Application health for onboarded apps.
- Added an ApplicationSet refresh hook after portal Git commits so new app
  directories are discovered inside the 60-second onboarding window.
- Added a GitOps-managed `portal-web` Application on `mgmt`.
- Added `infra/bootstrap/58-portal-web.sh` to build/load
  `mesh-loop/portal-web:0.1.0`.
- Added `make acceptance-phase08` with a Playwright browser test that submits
  the onboarding form and waits for the UI to report the app as running.

## Surprises

- Phase 8 required a small backend expansion: without a status endpoint, the UI
  could commit YAML but could not honestly show the "running within 60s" state.
- Argo CD's repo cache did not reliably notice portal commits fast enough for
  the UI acceptance loop, even with the apps ApplicationSet polling every 10
  seconds. Annotating the ApplicationSet after each commit gives deterministic
  demo timing without changing the GitOps ownership model.
- Vite 5 pulled a vulnerable esbuild version in dev dependencies, so the web
  toolchain was pinned to Vite 7.3.2 and PostCSS 8.5.10.

## Deviations

- The Access Requests screen is a Phase 9 preview. It renders the inbox and
  request surface, but approve, deny, revoke, and policy commits remain Phase 9
  scope.

## Acceptance

- Run `make acceptance-phase08`.
