# Phase 14 Build Log

## What changed

- Added an east workload-cluster `mesh-authz-ingress` Gateway for the end-user
  JWT demo.
- Extended checkout with `/authz-demo`, including explicit forwarded-token and
  dropped-token paths. The demo calls `pricing-east` for the downstream pricing
  leg so the user-token propagation scenario stays local and deterministic.
- Extended inventory with a small app-level JWT validation and tenant/customer
  authorization check.
- Added Phase 14 ingress, pricing, and inventory JWT policy presets.
- Added portal access-request fields for token mode, scopes, audiences,
  methods, and user-token propagation.
- Added `make demo-jwt-scope` and `make acceptance-phase14`.

## Notes

The demo avoids `outputClaimToHeaders` and token exchange. It forwards the
original user token and validates it again downstream. The wrong-tenant case is
accepted only when inventory returns its application-level authorization denial
and the app log contains `inventory authorization denied`.

## Verification

- `make demo-jwt-scope`
- `make acceptance-phase14`
