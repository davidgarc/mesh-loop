# Phase 13 Build Log

## What changed

- Added `apps/token-issuer`, a demo-only JWT issuer with JWKS and deterministic
  user plus GitHub Actions-like OIDC fixtures.
- Deployed the issuer to `authz-system` in both workload clusters.
- Kept the issuer cluster-local in each workload cluster so JWKS validation does
  not depend on cross-cluster/global service routing.
- Added token/client helpers under `demos/authz/`.
- Updated sample image bootstrap to build and load `mesh-loop/token-issuer`.

## Notes

The issuer uses a deterministic demo RSA keypair so both workload clusters
publish the same JWKS. This is intentional for local demo reproducibility and
is not a production key-management pattern.

## Verification

- `cd apps/token-issuer && GOCACHE=/private/tmp/mesh-loop-go-cache go test ./...`
- `make acceptance-phase13`
