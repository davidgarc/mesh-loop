# Authorization Roadmap

`mesh-loop` v1 proves service-to-service authorization with Istio ambient
identity. The v2 authorization extension adds the request-token patterns that
large enterprises normally associate with API gateways: OAuth/JWT validation,
scope checks, machine-token federation, and policy-engine delegation.

The platform position is layered:

| Capability | Demo control point | Implementation path | Notes |
|---|---|---|---|
| Workload identity | ztunnel | Istio mTLS and SPIFFE principals | Answers which workload is calling. |
| L4 default-deny | ztunnel | `AuthorizationPolicy` with selectors | Used for service identity and port gates. |
| External user JWT validation | Ingress `Gateway` | `RequestAuthentication` with JWKS | Validates issuer, audience, signature, and expiry. |
| Edge OAuth scope checks | Ingress `Gateway` | `AuthorizationPolicy` on `request.auth.claims` | Checks method, path, audience, and edge scope. |
| Gateway-to-backend reachability | ztunnel | L4 `AuthorizationPolicy` from gateway service account | Required when backend services are under default-deny. |
| User token propagation | Application hop | Forward original `Authorization: Bearer` token | Demo path; makes downstream user context visible. |
| Downstream JWT validation | Waypoint-enrolled `Service` | `RequestAuthentication` with `targetRefs` | Revalidates the forwarded token near the callee. |
| Downstream scope checks | Waypoint-enrolled `Service` | `AuthorizationPolicy` with source principal and JWT claims | Requires both workload identity and token scope. |
| App-level resource authorization | Application code | Validate JWT against JWKS before using claims | Tenant/customer/resource decisions stay in the app. |
| GitHub Actions-like OIDC job tokens | Ingress `Gateway` | Trusted issuer plus repository/ref/environment claims | Simulates external automation federation. |
| Opaque token introspection | External authorizer | Envoy `ext_authz` provider | Native Istio cannot introspect opaque tokens. |
| OPA/Rego policy | Gateway or waypoint | `AuthorizationPolicy action: CUSTOM` | Phase 16; for richer enterprise policy. |
| CEL-like policy | External authorizer or ADR outcome | Avoid raw EnvoyFilter as default | Phase 17 decision point. |
| API keys, quotas, monetization | API gateway | Keep gateway/API-management platform | Not a service-mesh replacement target. |
| Public OIDC login/developer portal | API gateway or identity-aware edge | Keep gateway/API-management platform | Outside the v2 mesh demo scope. |

The local token issuer is intentionally a mock IdP. It keeps the demo
repeatable on a laptop, but the contract is the real production contract:
trusted issuer, published JWKS, expected audiences, signed JWTs, and claims
that policies can match. Replacing the mock with Keycloak, Entra ID, GitHub
OIDC, or another issuer should change issuer URLs and trust configuration, not
the authorization layering.

For the multi-cluster demo, the mock issuer runs in each workload cluster as a
cluster-local service. It is not exposed as a global service because policy and
application validators should fetch the JWKS from their local cluster instead
of depending on cross-cluster service routing. The two local issuers use the
same deterministic demo public/private keypair so repeatable fixtures validate
in both clusters. That is only a local-demo shortcut; production should use a
real IdP with normal key custody and rotation.

## Flow 1: End-User OAuth/OIDC

The Phase 14 demo uses a browser/API-client style caller with an end-user
OAuth/OIDC access token:

```text
client
  -> east ingress Gateway
  -> checkout
  -> downstream waypoint
  -> inventory application authorization
```

The ingress gateway validates the external JWT and checks the edge operation:

```text
ALLOW if:
  issuer == mesh-loop-user-idp
  audience contains mesh-loop-checkout
  scope/scp contains checkout:order
  method == GET
  path == /authz-demo
```

`checkout` receives the original bearer token because the ingress
`RequestAuthentication` uses `forwardOriginalToken: true`. `checkout` then
forwards that original token to downstream services. The downstream waypoint
revalidates the token and combines request identity with mesh identity:

```text
ALLOW if:
  source principal == mesh.local/ns/checkout/sa/default
  issuer == mesh-loop-user-idp
  audience contains mesh-loop-inventory
  scp contains inventory:read
  method == GET
  path == /stock
```

The inventory app still performs a domain authorization decision. It validates
the forwarded JWT against JWKS and checks that the requested `customer_id`
matches the token's `customer_id` claim. This proves the service mesh can take
over gateway-style request validation and coarse authorization without taking
business authorization out of the app.

The demo intentionally does not use `outputClaimToHeaders`. Claim headers are
easy to spoof unless every untrusted inbound header is stripped and all bypass
paths are closed. The demo uses the clearer and safer Option A: forward the
original token and let the application validate it before trusting user claims.

The demo also does not implement token exchange. In production, exchanging an
external user token at the mesh edge for a short-lived, audience-limited
internal token can reduce replay risk and narrow downstream privileges. That is
documented as a hardening pattern, not a Phase 14 requirement.

## Flow 2: External CI/CD OIDC

The Phase 15 demo simulates GitHub Actions-style workload identity:

```text
fake GitHub Actions runner
  -> east ingress Gateway
  -> pricing
```

The fake runner is outside the mesh, so it does not have an Istio source
principal. Its identity is the signed OIDC token. The ingress gateway validates
the trusted CI/CD issuer and checks workflow claims:

```text
ALLOW if:
  issuer == mesh-loop-github-actions
  audience contains mesh-loop-ci
  repository_owner == mesh-loop-labs
  repository == mesh-loop-labs/checkout
  ref == refs/heads/main
  environment == prod
  scp contains deploy:pricing
```

Once the request is inside the mesh, normal service-mesh controls still apply.
If the request needs to call other services, those internal calls can use
workload identity, forwarded token context, or a production token-exchange
pattern.

Under ambient default-deny, the gateway's L7 authorization decision is not the
same as backend network authorization. The target service still needs an
explicit ztunnel L4 allow rule for the ingress gateway service account on the
served port. Service-specific L7 JWT, scope, method, path, and workload-source
checks remain on the waypoint-enrolled service when the flow needs downstream
authorization.

## Policy Attachment Rules

- Ingress JWT policies attach to the ingress `Gateway` with `targetRefs`.
- Downstream JWT policies attach to waypoint-enrolled `Service` resources with
  `targetRefs`.
- ztunnel L4 policies use selectors for workload-level port gates.
- `RequestAuthentication` is never enough by itself for protected operations;
  every protected path also needs an `AuthorizationPolicy` that positively
  requires a valid request principal and expected claims.
- The demo uses one token location: `Authorization: Bearer`.
