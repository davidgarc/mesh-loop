# Phase 12 Build Log

## What changed

- Added `docs/authorization-roadmap.md` with the gateway-vs-mesh capability
  map and the two concrete flows for end-user OAuth/OIDC and external CI/CD
  OIDC.
- Added ADR 0007 for the token authorization layering decision.
- Refined the roadmap to separate external JWT identity, in-mesh SPIFFE
  identity, and application resource identity.
- Documented that ingress gateway L7 allow decisions still need explicit
  ztunnel L4 backend allowance when protected services are under default-deny.
- Added `make acceptance-phase12`.

## Notes

The demo path uses original-token forwarding and downstream revalidation. Token
exchange is documented as production hardening but is not part of the demo.

## Verification

- `make acceptance-phase12`
