# ADR 0007: Token Authorization Layers

## Status

Accepted for Phase 12 planning.

## Context

The v1 demo already shows mesh workload identity and owner-approved
service-to-service access. Enterprise API platform reviewers also expect OAuth
access-token validation, scope enforcement, machine-token federation, and an
answer for richer policy engines.

## Decision

Use a layered authorization model:

1. ztunnel enforces ambient mTLS, SPIFFE workload identity, and L4 default-deny.
2. An ingress Gateway validates external end-user and machine JWTs.
3. Waypoints revalidate forwarded end-user JWTs for downstream service calls.
4. `AuthorizationPolicy` combines JWT claims with workload source principals.
5. Applications keep business/resource authorization.
6. External authorization handles complex enterprise policy and opaque-token
   introspection when native Istio policy is not expressive enough.

Phase 14 forwards the original user token and revalidates it downstream. It
does not use claim headers or token exchange. Token exchange remains a
production hardening option.

Phase 15 simulates GitHub Actions OIDC federation by minting CI/CD tokens with
repository, ref, workflow, and environment claims.

## Consequences

- The demo answers the API-gateway scope-enforcement objection without
  overclaiming that a mesh replaces all API-management capabilities.
- Downstream services can require both a trusted workload principal and valid
  user token claims.
- External automation can be authorized even when it has no mesh identity.
- The app still owns customer, tenant, entitlement, and resource-level
  decisions.
- Opaque tokens and policy checks that require external data move to the Phase
  16 external authorizer path.

## Alternatives Considered

- **Only use mTLS identity.** Too weak for the OAuth-scope objection.
- **Only validate tokens at ingress.** Misses downstream service-specific scope
  checks and does not prove mesh-native L7 authorization.
- **Copy claims into headers.** Useful in controlled environments, but less
  safe for the demo because spoofing and bypass paths are easy to misunderstand.
- **Implement token exchange in the demo.** Production-relevant but too much
  machinery for the Phase 14 story.
- **Use raw EnvoyFilter/CEL as the default.** Powerful but operationally less
  maintainable than Istio security APIs plus named external authorizers.

