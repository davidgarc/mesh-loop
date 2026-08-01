# Mesh Loop federation decision report

Status: evidence review and architecture decision input; no product implementation is authorized by this document.

Date: 2026-07-31

Tested runtime: Istio/ztunnel 1.30.3, Kubernetes/Kind 1.35.0

## Executive recommendation

Keep B01 and B02 as separately rooted, separately named SPIFFE/Istio trust domains. Within each business domain, use the supported ambient multi-primary/multi-network model: one mesh ID, one trust-domain name, and one root hierarchy shared by that domain's clusters, with per-cluster or otherwise scoped intermediate issuers.

For the inter-domain boundary, use the independently rooted B01 egress Gateway to B02 ingress Gateway pattern that succeeded live. Describe and authorize it accurately:

- B02 authenticates and authorizes the **B01 gateway identity** at the cross-domain listener.
- B02 workloads authenticate the **B02 ingress gateway identity** after local HBONE origination.
- The original B01 workload identity does **not** survive gateway mTLS termination as L4 identity.

The remaining product decision is therefore semantic, not another ambient configuration choice:

1. If gateway/domain-level authorization is sufficient for the first demo, implement that narrow boundary and label it as such.
2. If B02 must authorize an individual B01 workload, first authorize and live-prove a workload-attested signed-assertion broker/verifier. Do not add the federation UI until that attribution path works end to end.
3. If the original B01 SPIFFE identity must remain the direct L4 mTLS identity at B02, current Istio ambient is not the platform for this boundary; authorize a separate data-plane evaluation instead of weakening trust-domain isolation.

Do not use a shared B01/B02 root, a shared trust-domain name, `trustDomainAliases`, pooled trust bundles, WDS identity rewriting, or hidden gateway re-origination to force a green demo.

## Decision at a glance

| Topology | Roots and issuers | URI trust domains | Live direct path | Identity B02 can enforce | Decision |
|---|---|---|---|---|---|
| In-domain ambient multicluster | one domain root; multiple intermediates allowed | one shared domain name | succeeds in the control and is the official model | original workload SPIFFE identity | use within B01 and within B02 |
| Shared root, distinct trust domains | one root; NCA01/NCA02 | B01 and B02 distinct | fails on exact gateway URI SAN | none; outer HBONE fails | do not use |
| Independent roots, distinct trust domains, direct ambient | separate roots/issuers | B01 and B02 distinct | no bundle: `UnknownIssuer`; exchanged roots: exact URI SAN failure | none; outer HBONE fails | not viable in current ambient |
| Independent roots, gateway boundary | separate roots/issuers plus listener-local cross-root bundles | B01 and B02 distinct | succeeds | B01 gateway at ingress; B02 ingress at callee | recommended proven boundary |
| Gateway plus signed workload assertion | same as gateway boundary | B01 and B02 distinct | gateway path proven; assertion path not live-proven | gateway at L4 plus asserted workload at L7 | next spike only if workload attribution is required |

## Three layers that must not be conflated

### A. SPIFFE and PKI facts

A root CA, an intermediate issuing CA, and a SPIFFE trust domain solve different problems.

| Concept | What it means | What equality means | What it does not mean |
|---|---|---|---|
| Root CA / trust anchor | the cryptographic endpoint used to validate an X.509 chain | two leaves may chain to the same anchor | the leaves have the same SPIFFE identity namespace |
| Intermediate issuer | a delegated CA that signs workload leaves | clusters can issue independently beneath one root | each intermediate is automatically a distinct trust domain |
| SPIFFE trust domain | the authority component of a SPIFFE URI, such as `b01.aguilanet.local` | identities occupy the same administrative/security namespace | the name can be inferred safely from an X.509 root |
| SPIFFE bundle | keys authoritative for one named trust domain | a verifier can validate SVIDs for that domain | bundles from different domains may be pooled without their domain binding |

The [SPIFFE ID specification](https://github.com/spiffe/spiffe/blob/main/standards/SPIFFE-ID.md#2-spiffe-identity) defines the trust-domain name as the URI authority and the identity namespace. The [Trust Domain and Bundle specification](https://spiffe.io/docs/latest/spiffe-specs/spiffe_trust_domain_and_bundle/) says a bundle is authoritative for one named trust domain and that validators must choose the bundle corresponding to the SVID's trust domain.

SPIFFE permits a cryptographic key or root to be reused across trust domains but strongly discourages it. Reuse weakens isolation and makes checking the URI trust-domain component critical. The [Federation specification](https://spiffe.io/docs/latest/spiffe-specs/spiffe_federation/) requires the `<trust-domain, bundle>` association to be preserved and explicitly warns against merging foreign-domain bundles into one undifferentiated pool.

The standards conclusion is therefore nuanced:

- **Shared root, different trust-domain names is technically representable by SPIFFE.** It is discouraged and requires domain-aware validation.
- **Shared root does not make different SPIFFE URI authorities equal.** Chain validity and identity equality are separate checks.
- **Different intermediates do not create different trust domains.** Multiple intermediates can issue identities in one trust domain under one root.

### B. Observed Istio ambient behavior

Current Istio 1.30.3 ambient multi-network treats the official managed multicluster as one mesh/trust-domain model. Its [multi-primary/multi-network guide](https://istio.io/latest/docs/ambient/install/multicluster/multi-primary_multi-network/) configures one mesh ID, reciprocal endpoint discovery, and dedicated HBONE east-west Gateways.

The live spikes and current source show two independent URI-domain constraints:

1. The observing Istiod constructs remote network gateway and split-horizon identities with its local MeshConfig trust domain. B01 therefore expects a B01-domain URI even when the actual remote gateway certificate contains a B02-domain URI ([Istio `convertGateway`](https://github.com/istio/istio/blob/1.30.3/pilot/pkg/serviceregistry/ambient/workloads.go#L1411-L1423), [split-horizon workload](https://github.com/istio/istio/blob/1.30.3/pilot/pkg/serviceregistry/ambient/multicluster.go#L768-L789)).
2. The destination ztunnel first validates the client certificate chain and then requires the client SPIFFE URI trust domain to equal the server workload certificate's trust domain ([ztunnel `TrustDomainVerifier`](https://github.com/istio/ztunnel/blob/1.30.3/src/tls/workload.rs#L53-L115)).

Adding a root can advance a failure from `UnknownIssuer` to exact SAN verification. It cannot teach WDS to represent a foreign URI trust domain or disable the inbound trust-domain check.

### C. Gateway-federation design

A dedicated cross-domain Gateway listener is a conventional terminated security boundary, not direct workload-identity federation. It can coexist with standard in-domain east-west HBONE infrastructure when it is kept separate by workload, listener/port, credential, routing, and policy ownership.

At this boundary:

- the B01 egress Gateway presents a B01 gateway certificate;
- the B02 ingress Gateway validates that certificate with a listener-local B01 public root and authorizes its exact URI SAN;
- the B02 ingress Gateway presents its own B02 server certificate, which B01 validates with a listener-local B02 public root and exact URI SAN; and
- after termination, B02 ingress originates local HBONE with its B02 mesh identity.

That design preserves business-domain isolation and makes trust exchange explicit. It does not preserve the caller's L4 identity.

## Identity-path diagrams

### Supported in-domain ambient double HBONE

```mermaid
sequenceDiagram
    participant C as B01 workload
    participant Z1 as B01 source ztunnel
    participant EW as B01 remote-network east-west Gateway
    participant Z2 as B01 destination ztunnel
    participant S as B01 service
    C->>Z1: local captured request
    Z1->>EW: outer HBONE, same-domain gateway identity
    Note over Z1,Z2: inner HBONE retains original workload SPIFFE identity
    EW->>Z2: relay inner HBONE
    Z2->>Z2: validate caller chain and same URI trust domain
    Z2->>S: deliver request
```

The shared-root same-domain control reproduced the important semantic result: the destination ztunnel observed the original caller identity even though B01 and B02 clusters used different intermediate issuers.

### Distinct-domain direct ambient failure

```mermaid
sequenceDiagram
    participant Z1 as B01 source ztunnel
    participant W as B01 WDS
    participant EW2 as B02 east-west Gateway
    W-->>Z1: expect spiffe://b01.../sa/spike-eastwest
    Z1->>EW2: outer HBONE
    EW2-->>Z1: present NCA02 leaf spiffe://b02.../sa/spike-eastwest
    Z1-xEW2: reject exact URI SAN mismatch
    Note over Z1,EW2: common root removes UnknownIssuer but does not change URI identity
```

### Proven gateway-federation boundary

```mermaid
sequenceDiagram
    participant C as Original B01 workload
    participant EG as B01 federation egress
    participant IG as B02 federation ingress
    participant Z2 as B02 ztunnel
    participant S as B02 service
    C->>EG: B01-local request
    EG->>IG: cross-domain mTLS
    Note over EG,IG: peer identity = B01 gateway; exact B02-owned allow
    IG->>Z2: originate B02-local HBONE
    Note over IG,Z2: source identity = B02 ingress gateway
    Z2->>S: deliver under B02 policy
```

## Spike 1: independent roots, direct ambient

### Question

Can public-root exchange enable official ambient multi-network double HBONE between independently rooted B01 and B02 trust domains while retaining the original B01 workload identity?

### Setup

- Istio/ztunnel 1.30.3 on two Kubernetes 1.35.0 Kind primaries.
- B01 and B02 had different roots, different intermediate issuers, and different URI trust domains.
- Official reciprocal remote endpoint discovery and ambient east-west HBONE Gateways.
- B02-only service exported into the multicluster service view.
- Stage 1 used local roots only; stage 2 concatenated both public roots into each ztunnel trust source.

Root SHA-256 fingerprints:

- B01: `3C:E3:A7:52:DE:C2:CB:35:32:18:C6:C4:94:5A:FF:3B:FA:FE:B0:5D:7F:18:40:2A:59:F2:DD:6E:4E:1A:15:01`
- B02: `81:5C:EE:FE:9C:64:8B:C5:0C:18:CE:5A:D0:74:63:2A:6F:8E:6E:6B:C8:30:E8:A5:F8:0B:67:6A:2D:44:A1:5B`

### Validation matrix

| State | Expected | Observed |
|---|---|---|
| B01 lacks B02 root | chain authentication failure | outer HBONE failed with `UnknownIssuer` |
| Both public roots delivered | advance past chain validation | both ztunnels showed both root fingerprints |
| Exchanged roots, distinct URI domains | authenticate B02 gateway only if foreign identity is representable | failed exact SAN: expected B01 gateway URI, received B02 gateway URI |
| Original B01 identity at B02 | B02 access event names B01 caller | not reached; outer connection failed |

### Result

Not viable in current native ambient. Bundle delivery worked; WDS foreign-domain representation and ztunnel trust-domain equality were the blockers.

### Confidence and limits

High confidence for the tested version/topology. The outer failure was live-proven and current source establishes the second inbound constraint. The test did not rewrite WDS or bypass the outer check, so the distinct-domain inner rejection is source-backed, not live-injected.

### No-claim boundary

- This is not evidence that SPIFFE Federation itself cannot work in another implementation.
- This is not evidence that a sidecar-based federation path cannot work.
- Public-root concatenation was manual/static trust exchange, not the SPIFFE Federation protocol.
- No B02 response or B02-observed original caller was claimed.

Detailed artifact: [`spikes/ambient-federation/RESULTS.md`](../../spikes/ambient-federation/RESULTS.md)

## Spike 2: cross-trust-domain gateway federation

### Question

Can independently rooted B01/B02 ambient domains establish an explicit Gateway-to-Gateway mTLS boundary, let B02 authorize the exact B01 gateway identity, and safely inject traffic into B02 ambient?

### Setup

- Separate B01/B02 roots and URI trust domains remained intact.
- A B01 egress Gateway held a client credential chaining to B01 and trusted the B02 public root for the exact B02 ingress SAN.
- A B02 ingress Gateway held a server credential chaining to B02 and trusted the B01 public root for client authentication.
- B02 owned the cross-domain listener policy and the B02 callee's local ingress allow.
- Foreign roots were listener-local Gateway credentials, not ambient-mesh root imports.

Gateway identities:

```text
spiffe://b01.spike.mesh.local/ns/federation-system/sa/b01-federation-egress
spiffe://b02.spike.mesh.local/ns/federation-system/sa/b02-federation-ingress
```

### Validation matrix

| State | Observed result | Evidence |
|---|---|---|
| B02 listener lacks B01 root | `503` | B02 rejected the B01 client chain |
| B02 trusts B01 root, no B02 grant | `403` | B02 named DENY-all and recorded the good B01 gateway SAN |
| Exact B01 gateway allow | `200` | B02 marker returned; exact B01 gateway SAN logged |
| Trusted impostor gateway SAN | `403` | B02 logged RBAC denial for the wrong URI SAN |
| B02 local injection | success | B02 ztunnel connected ingress to callee under B02 ingress identity |

### Result

Viable as an explicit network-identity boundary. B02 can authenticate and authorize the B01 gateway, then enforce the B02 ingress gateway as the local source to the callee.

### Confidence and limits

High confidence for the gateway identity and routing semantics on the tested runtime. The exact negative and positive cases were live-proven. The per-workload assertion design was analyzed but not live-proven because no attesting issuer/broker existed in the spike.

### No-claim boundary

- The B01 gateway identity is not the original B01 workload identity.
- The B02 callee sees the B02 ingress identity, not the B01 gateway or caller.
- A hand-signed JWT would not prove workload attestation.
- Istio JWT validation alone does not provide one-time replay detection or workload-attested issuance.
- SPIRE is not required for the proven gateway pattern and was not introduced.

Detailed artifact: [`spikes/gateway-federation/RESULTS.md`](../../spikes/gateway-federation/RESULTS.md)

## Spike 3: shared root, separate intermediates, distinct trust domains

### Question

If B01 and B02 share one root but use NCA01/NCA02 and different SPIFFE URI trust-domain names, will direct ambient accept the shared chain and preserve the original caller, or still reject the URI trust-domain mismatch?

### Setup

- One common root with SHA-256 fingerprint `6A:15:9E:44:98:D2:73:47:E4:0C:A9:84:BA:AF:A5:F6:DD:B0:EF:83:2F:E3:82:87:59:F8:3A:F3:8A:A9:5E:D0`.
- Distinct NCA01/NCA02 intermediate certificates and keys, both verified to that root.
- Primary case: `b01.aguilanet.local` and `b02.aguilanet.local` URI trust domains.
- Control: changed only B02's URI trust-domain name to `b01.aguilanet.local`; retained NCA02 and the common root.

### Validation matrix

| Case | Caller | Sibling | B02 observation |
|---|---:|---:|---|
| Shared root, distinct URI domains | exit 56 | exit 56 | not reached; outer exact SAN mismatch |
| Shared root, same URI domain, no policy | exit 0 | exit 0 | B02 marker returned |
| Same domain, exact caller allow | exit 0 | exit 56 | exact original caller allowed; sibling rejected |

The primary error was exact and contained no `UnknownIssuer`:

```text
expected SAN spiffe://b01.aguilanet.local/ns/istio-system/sa/spike-eastwest
got          spiffe://b02.aguilanet.local/ns/istio-system/sa/spike-eastwest
```

The control retained NCA02 and produced:

```json
{"destination":"B02-shared-root-spike","issuer":"NCA02"}
```

B02 ztunnel observed `spiffe://b01.aguilanet.local/ns/caller/sa/b01-caller`; exact caller policy succeeded and `b01-sibling` was rejected.

### Result

A common root removes chain failure but does not make distinct SPIFFE URI trust domains equivalent in current ambient. The successful same-domain/NCA02 control proves that different intermediate issuers are not the blocker.

### Confidence and limits

High confidence: 34 deterministic assertions passed across exact roots, issuers, leaf chains, effective MeshConfig/WDS identity, failure semantics, destination proof, original caller observation, exact allow, and sibling denial. The distinct-domain path failed at the outer check; the inner trust-domain check remains source-verified rather than live-reached.

### No-claim boundary

- The successful control is one trust domain and is not cross-domain federation.
- The shared root was test-only; SPIFFE discourages this topology across trust domains.
- This result does not justify changing B01/B02 to a common root or name.

Detailed artifact: [`spikes/shared-root-distinct-domain/RESULTS.md`](../../spikes/shared-root-distinct-domain/RESULTS.md)

## What earlier explanations need correction

One standards explanation needs correction; the runtime conclusions do not.

Incorrectly broad formulation:

> Different SPIFFE trust domains must have different CA roots, so a shared root inherently means one trust domain.

Correct formulation:

> A SPIFFE trust domain is a URI identity namespace with a named bundle binding. Different trust domains can technically publish/reuse the same root key, though SPIFFE strongly discourages it. A domain-aware verifier must still validate the URI trust-domain component. Current Istio ambient performs those URI-domain checks and does not natively model the tested direct cross-domain path.

The independent-root spike's conclusion remains valid, but its cause is now more precisely decomposed:

1. without the foreign root, chain validation fails;
2. with a usable root—whether imported or already common—the exact URI SAN still fails; and
3. if the outer identity model were extended, current inbound ztunnel still requires the caller and destination workload to share a URI trust-domain name.

The gateway spike's explanation also remains valid: gateway termination creates a new authenticated principal at each L4 segment. That is not a flaw; it is the intended security-boundary semantics and must be represented truthfully.

## Viable architecture options and decision criteria

### Option 1 — proven gateway/domain authorization

Use when the demo can truthfully say, “B02 has granted this B01 federation gateway access to the exported B02 service.”

Certificate and policy shape:

| Boundary side | Certificate | Trust bundle | Authorization owner |
|---|---|---|---|
| B01 egress client | B01-rooted `.../sa/b01-federation-egress` | listener trusts exact B02 ingress SAN under B02 root | B01 owns allowed export/routing |
| B02 ingress server | B02-rooted `.../sa/b02-federation-ingress` | listener trusts B01 root for client auth | B02 allows exact B01 gateway SAN |
| B02 ambient injection | B02 ingress mesh SVID | normal B02 mesh root | B02 service allows exact B02 ingress identity |

Keep this listener distinct from in-domain east-west HBONE through a dedicated Gateway deployment or, at minimum, a dedicated listener/port, Service, SDS credentials, routing configuration, and policies. Do not attach the cross-domain root to ztunnel's general ambient trust source.

Decision criteria:

- Choose this now if domain/gateway identity is sufficient.
- It has the smallest proven component set and the clearest revocation boundary.
- Portal language and grants must be gateway/export scoped, not per-workload identity scoped.

### Option 2 — gateway boundary plus workload-attested assertion

Use only when B02 must make an application-layer decision about the original B01 workload while accepting gateway L4 termination.

Narrowest additional pattern:

```mermaid
sequenceDiagram
    participant C as B01 workload
    participant AB as B01 assertion broker at egress
    participant IG as B02 ingress
    participant V as B02 verifier/ext-authz
    participant S as B02 service
    C->>AB: request; local mesh authenticates caller SPIFFE ID
    AB->>AB: authorize export; strip caller assertion; sign short-lived JWT
    AB->>IG: gateway mTLS plus signed assertion
    IG->>IG: require exact B01 gateway mTLS identity
    IG->>V: verify issuer, audience, scope, target, expiry and request binding
    V->>V: optional jti replay check
    V-->>IG: allow exact asserted workload
    IG->>S: B02-local HBONE under ingress identity
```

Issuer and claims:

- B01 owns the assertion broker and signing key.
- The broker derives `sub` from the local proxy-authenticated B01 SPIFFE caller; the application cannot choose it.
- The token should bind `iss`, `aud`, `sub`, target service, allowed scope/action, `iat`, short `exp`, `jti`, and, where required, method/path/body digest or another request proof.
- The broker strips or overwrites any caller-provided assertion header.

Verification and replay:

- B02 ingress uses [RequestAuthentication](https://istio.io/latest/docs/reference/config/security/request_authentication/) and AuthorizationPolicy to require the exact B01 gateway mTLS principal plus a valid B01-issued token with the intended audience/claims.
- Istio validates signature/issuer/audience and exposes claims for policy, but it is not the attesting issuer and does not by itself provide strict one-time `jti` replay detection.
- If replay resistance beyond short expiry is required, add a narrow B02 ext-authz or application verifier with request binding and a bounded replay cache.

Decision criteria:

- Choose this only after a live spike proves attested issuance, header overwrite, good/bad workload decisions, wrong audience/scope, expiry, replay behavior, revocation, and B02 destination proof.
- This is an L7 delegated identity, never the original L4 mTLS principal.
- SPIRE is not necessary unless a separate design decision selects it to operate the broker's identity/key lifecycle.

### Option 3 — preserve original cross-domain L4 SPIFFE identity

Use when product semantics require the B02 enforcement point to see the original B01 workload as the mTLS peer.

Current ambient cannot satisfy this in the tested native topology. The next step would be a separately authorized evaluation of a data plane/control plane with explicit foreign trust-domain-to-bundle mapping and cross-domain client acceptance, such as a carefully scoped sidecar federation design or another SPIFFE-aware boundary implementation.

Decision criteria:

- Choose only if original L4 identity is non-negotiable.
- Require live negative/positive proof before any main replatform.
- Do not assume sidecar support; prove chain selection, exact foreign SAN, policy, routing, revocation, and identity observation.

### Rejected option — merge B01 and B02 identity domains

A common root plus common trust-domain name succeeds technically and matches ordinary in-domain multicluster. It does not satisfy the settled business requirement that B01 and B02 remain separately administered identity/trust domains. `trustDomainAliases` similarly makes foreign names equivalent and is outside the desired boundary semantics.

## Recommended gated sequence

1. Keep the main safe baseline: distinct B01/B02 roots and trust-domain names, no foreign ztunnel bundle, no foreign workload grant.
2. Record the product decision: gateway/domain identity only, delegated workload assertion, or original L4 workload identity.
3. If gateway/domain identity is accepted, implement the already-proven boundary infrastructure and runtime acceptance before any portal integration.
4. If delegated workload identity is required, run the assertion broker/verifier spike first. Stop if attestation or replay semantics cannot be proven.
5. Add a narrow portal journey only after the selected infrastructure path has live negative and positive acceptance evidence. The portal must display gateway identity and asserted workload identity as different facts.

## Evidence index and reproducibility

Version-controlled spike reports:

- [`spikes/ambient-federation/ARCHITECTURE.md`](../../spikes/ambient-federation/ARCHITECTURE.md)
- [`spikes/ambient-federation/RESULTS.md`](../../spikes/ambient-federation/RESULTS.md)
- [`spikes/gateway-federation/ARCHITECTURE.md`](../../spikes/gateway-federation/ARCHITECTURE.md)
- [`spikes/gateway-federation/RESULTS.md`](../../spikes/gateway-federation/RESULTS.md)
- [`spikes/shared-root-distinct-domain/ARCHITECTURE.md`](../../spikes/shared-root-distinct-domain/ARCHITECTURE.md)
- [`spikes/shared-root-distinct-domain/RESULTS.md`](../../spikes/shared-root-distinct-domain/RESULTS.md)

Ignored raw evidence retained in this worktree:

```text
.demo/ambient-federation-spike/evidence/
.demo/gateway-federation-spike/evidence/
.demo/shared-root-distinct-domain-spike/evidence/
```

Deterministic validators:

```bash
./spikes/gateway-federation/validate-evidence.sh
./spikes/shared-root-distinct-domain/validate-evidence.sh
```

The shared-root spike's disposable clusters/networks were deleted. Its pre/post Kind inventory matched exactly: `east`, `mgmt`, `openmeshguard-e2e`, and `west`. The main runtime separation acceptance passed after cleanup; B01/B02 retained different roots and local-only workload identities, both live MeshConfigs had `caCertificates: []`, and B02 contained zero B01-principal authorization grants.

## No product-change authorization

This report consolidates evidence and frames the next owner decision. It does not authorize changes to main mesh infrastructure, portal state/flows, service exports, authorization reconciliation, trust bundles, roots, aliases, UI, commit history, remote branches, or pull requests.
