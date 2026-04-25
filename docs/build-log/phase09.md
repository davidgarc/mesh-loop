# Phase 9 Build Log

## Implemented

- Added approve, deny, and revoke endpoints for `access-requests`.
- Added portal-owned Istio `AuthorizationPolicy` rendering under
  `gitops/mesh-policies/<cluster>/<callee>/from-<caller>.yaml`.
- Added Gitea delete support so revocation removes generated policy files.
- Seeded the sample `checkout`, `pricing`, and `inventory` apps into the portal
  database on startup without rewriting their richer GitOps manifests.
- Added default-deny pricing policies for `east` and `west`.
- Completed the React Access Requests screen with submit, approve, deny, and
  revoke actions; Catalog app details now show active grants and callee-side
  revocation, and can open the request form with the selected app as caller.
- Added `make demo-zero-trust` and `make acceptance-phase09`.

## Validation

- `ruff format --check portal/api`
- `ruff check portal/api`
- `pytest` from `portal/api`
- `npm --prefix portal/web run build`

Full `make acceptance-phase09` is the runtime validation path because it needs
the Kind clusters, Gitea, Argo CD, Istio, the portal, and live mesh traffic.

## Notes

- The generated policy enforces source workload identity and destination port.
  The requested path is stored in annotations for audit; path enforcement is
  deferred until the demo has a waypoint/L7 policy layer.
- Source principals use the demo mesh trust domain configured in Istio values:
  `mesh.local/ns/<namespace>/sa/default`.
- `mesh-loop-policies` now polls every 10 seconds. The portal refreshes both
  the ApplicationSet and the concrete `mesh-policy-<cluster>-<app>`
  Application after approval and revocation so Argo CD does not sit on a cached
  directory revision.
