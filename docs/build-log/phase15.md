# Phase 15 Build Log

## What changed

- Added GitHub Actions-like OIDC token fixtures to the local issuer.
- Added Phase 15 HTTPRoute and JWT policies for fake external CI/CD calls to
  pricing through the east ingress Gateway.
- Added `make demo-job-token` and `make acceptance-phase15`.

## Notes

The fake CI/CD caller has no mesh identity. Its external identity is represented
by OIDC claims such as repository owner, repository, ref, environment, audience,
and machine scope.

## Verification

- `make demo-job-token`
- `make acceptance-phase15`

