# Mesh Loop Manual Trust-Bundle Federation Architecture

> **Publishable version:** open
> [the self-contained HTML guide](manual-trust-bundle-federation.html) for the
> executive-and-engineering presentation.

## Status and scope

This guide defines the target architecture for demonstrating trust between two
independently administered Istio ambient meshes. It is a standalone companion
to the Mesh Loop demo: it explains the security model, the required proof, and
the limits of the claims the demo can make.

> **Target architecture, not current-state evidence:** the repository's
> existing `east`/`west` implementation is a single multicluster mesh with a
> shared mesh ID, trust domain, CA root, and reciprocal remote-cluster secrets.
> That implementation does not, by itself, prove the B01/B02 federation model
> in this guide. Do not claim this target is implemented until the validation
> sequence below passes against the running demo.

The target has three Kind clusters:

- `mgmt`: management and presentation services, outside both business trust
  domains.
- `B01`: one independently administered Istio ambient mesh and trust domain.
- `B02`: a second independently administered Istio ambient mesh and trust
  domain.

Examples use the following names. An implementation may choose different
names, but the mesh IDs and trust domains must remain distinct.

| Cluster | Mesh ID | Trust domain | Identity authority |
| --- | --- | --- | --- |
| `mgmt` | none | none | none for B01 or B02 workloads |
| `B01` | `mesh-loop-b01` | `b01.mesh.test` | B01 root and B01 cluster issuer |
| `B02` | `mesh-loop-b02` | `b02.mesh.test` | B02 root and B02 cluster issuer |

This is **manual trust-bundle federation**. It uses Istio CA, independently
generated demo roots, and an explicitly managed exchange of public trust
anchors. It is not an implementation of the SPIFFE Federation protocol and it
does not deploy SPIRE.

## Architectural decisions

1. **Use multiple meshes, not one multicluster mesh.** B01 and B02 have
   separate mesh IDs, trust domains, Istio control planes, and CAs.
2. **Keep identity authority local.** Neither business root private key is
   stored in `mgmt` or in the other workload cluster.
3. **Exchange public trust deliberately.** Each mesh imports only the foreign
   public trust anchor needed for the relationship, bound to the foreign trust
   domain.
4. **Keep trust and authorization separate.** A valid B01 certificate lets B02
   authenticate a B01 identity. Only a B02-owned authorization policy lets
   that identity call a B02 service.
5. **Do not alias trust domains.** There is no `trustDomainAliases` mapping
   between B01 and B02. Their identities remain visibly and semantically
   different.
6. **Do not share discovery or administration.** B01 and B02 do not watch each
   other's Kubernetes APIs, hold each other's cluster credentials, or use a
   shared Istio control plane.
7. **Keep management out of the data path.** `mgmt` may orchestrate, validate,
   and observe; B01-to-B02 application traffic does not transit it.
8. **Prove the effective identity at runtime.** A gateway diagram is not proof
   that the destination authorized the original workload identity.

These decisions follow Istio's distinction between a single mesh and
federated multiple meshes. Istio documents trust-bundle exchange as the way to
establish trust between meshes with different CAs, followed by local policy
for foreign identities.

## Topology and trust boundaries

```mermaid
flowchart LR
  operator(["Demo operator"])

  subgraph mgmt["Management cluster - outside B01 and B02 trust boundaries"]
    gitops["GitOps control"]
    portal["Portal"]
    validator["Demo orchestrator and validator"]
    observe["Optional read-only observability"]
  end

  subgraph b01["B01 trust boundary"]
    b01cp["B01 istiod and Istio CA"]
    b01zt["B01 ztunnel and optional waypoints"]
    caller["B01 caller\nspiffe://b01.mesh.test/ns/checkout/sa/checkout"]
    b01root["B01 root public certificate"]
  end

  subgraph b02["B02 trust boundary"]
    b02cp["B02 istiod and Istio CA"]
    b02edge["B02-owned exposure path\nidentity behavior must be proven"]
    b02zt["B02 ztunnel and optional waypoints"]
    service["B02 service\nspiffe://b02.mesh.test/ns/pricing/sa/pricing"]
    b02policy["B02-owned authorization policy"]
    b02root["B02 root public certificate"]
  end

  operator --> portal
  portal --> gitops
  gitops -. "separate managed-cluster credentials" .-> b01cp
  gitops -. "separate managed-cluster credentials" .-> b02cp
  validator -. "test control and evidence collection" .-> b01
  validator -. "test control and evidence collection" .-> b02
  observe -. "read-only telemetry" .-> b01
  observe -. "read-only telemetry" .-> b02

  b01root -. "manual public-bundle import" .-> b02cp
  b02root -. "manual public-bundle import for mutual TLS" .-> b01cp
  caller --> b01zt
  b01zt == "application traffic - never through mgmt" ==> b02edge
  b02edge ==> b02zt
  b02zt --> service
  b02policy -. "authorizes exact authenticated principal" .-> b02zt
```

The arrows from `mgmt` are control or evidence flows. They do not make `mgmt`
a member of either mesh. Central GitOps access can still be powerful, but it is
not identity issuance and does not require either business root private key.

### Boundary rationale

The management cluster is a separate administrative plane. A compromise there
could change configuration if its GitOps permissions are broad, but it should
not be able to mint B01 or B02 workload identities. Keep its credentials
separate, narrowly scoped, auditable, and revocable per workload cluster.

B01 and B02 are separate identity and policy authorities. Compromise of B01's
issuer can forge B01 identities and can affect any destination that trusts
B01, but it must not allow the attacker to mint B02 identities. Separate roots
make that containment visible and testable.

Federation opens a specific authentication relationship; it does not merge the
two security domains. The B02 operator remains authoritative for which B01
identities may reach each B02 service, method, path, and port.

## Control plane and data plane

### Management-plane responsibilities

`mgmt` may host:

- GitOps source and reconciliation controllers;
- the self-service portal;
- demo setup, teardown, test sequencing, and evidence collection; and
- optional read-only aggregation of metrics, logs, and traces.

`mgmt` must not:

- store B01 or B02 root private keys;
- issue B01 or B02 workload certificates;
- run a shared `istiod` for both meshes;
- make B01 and B02 members of one service registry;
- carry B01-to-B02 application traffic; or
- turn observability access into general administrative access.

If management GitOps reconciles both workload clusters, it uses two distinct
managed-cluster credentials. Neither credential is copied into the other
workload cluster. B01 and B02 therefore have no reciprocal Kubernetes API
administrative coupling.

### Workload control planes

Each workload cluster runs its own ambient control and data plane:

- one local `istiod` and Istio CA;
- a local CNI and ztunnel deployment;
- local waypoint proxies where Layer 7 policy or telemetry is required;
- local service discovery and policy resources; and
- a local certificate issuer chained only to that mesh's root.

There are no Istio remote-cluster secrets between B01 and B02. Neither
`istiod` watches the other Kubernetes API, and endpoint discovery is not
silently merged.

### Cross-mesh service location

Trust-bundle exchange solves peer authentication; it does not solve service
discovery or routing. B01 needs an explicit, narrowly scoped service contract
for the B02 destination, such as an operator-managed DNS name and service
entry that resolves to a B02-owned exposure endpoint. B02 decides which
services are exposed.

The exposure path may use a gateway or another routable endpoint, but it must
not be assumed to preserve the B01 workload identity. If a gateway terminates
mTLS and starts a new downstream connection, the immediate downstream identity
may be the gateway's identity rather than the original caller's. Headers such
as `X-Forwarded-Client-Cert` are not, by themselves, proof of an end-to-end
cryptographic workload identity.

The demo may claim workload-identity federation only when runtime evidence
shows that a B02-owned enforcement point evaluated the exact B01 principal. If
the selected exposure path cannot provide that evidence, the valid conclusion
is that the path demonstrates gateway-to-service trust, not preservation of
the original B01 workload identity.

## Identity and CA hierarchy

Istio represents a Kubernetes workload identity as a SPIFFE-formatted URI. For
example, a `checkout` service account in B01 has the certificate identity:

```text
spiffe://b01.mesh.test/ns/checkout/sa/checkout
```

In an Istio `AuthorizationPolicy`, the corresponding `principals` value omits
the URI scheme:

```text
b01.mesh.test/ns/checkout/sa/checkout
```

The two demo PKI hierarchies are independent:

```mermaid
flowchart TB
  b01root["B01 offline/demo root\nprivate key outside mgmt"]
  b01issuer["B01 per-cluster Istio CA issuer\nissuer key only in B01"]
  b01svid["B01 workload X.509 identities"]

  b02root["B02 offline/demo root\nprivate key outside mgmt"]
  b02issuer["B02 per-cluster Istio CA issuer\nissuer key only in B02"]
  b02svid["B02 workload X.509 identities"]

  b01root --> b01issuer --> b01svid
  b02root --> b02issuer --> b02svid

  b01root -. "public certificate only" .-> b02trust["B02 foreign trust bundle"]
  b02root -. "public certificate only" .-> b01trust["B01 foreign trust bundle"]
```

For this local demonstration, each root signs one per-cluster Istio CA
intermediate. Only the intermediate certificate and private key are installed
as that cluster's Istio CA issuer. Root private keys stay on a controlled
operator path outside `mgmt` and both workload clusters after signing. The
demo must never commit any private key to source control or runtime Git.

Istio's documented `cacerts` mechanism supplies the local CA certificate,
issuer private key, root certificate, and certificate chain. Foreign roots are
additional validation anchors; they do not replace the local issuer.

### Why independent roots

| Property | Independent B01/B02 roots | Shared corporate root |
| --- | --- | --- |
| Administrative ownership | Separate and explicit | Ultimately shared |
| Compromise blast radius | Bounded to identities under the compromised root and parties that imported it | A root compromise can affect every chained domain |
| Federation proof | Missing import produces a meaningful authentication failure | A pre-trusted common root can make the import step meaningless |
| Rotation and lifecycle | Each domain chooses its own schedule | Coordinated under common governance |
| Policy identity | Foreign domain remains visibly foreign | Different intermediates may still share one root authority |

A shared corporate root can be appropriate when an organization intentionally
chooses a single identity authority, common assurance level, and coordinated
lifecycle. It is not appropriate for this demo because it blurs the boundary
the demo is intended to prove. Separate intermediates beneath one common root
are still a common-root design.

## Manual trust-bundle exchange

For B02 to authenticate B01, the B02 control plane receives B01's public trust
anchor and binds it specifically to `b01.mesh.test`. Istio exposes this model
through `meshConfig.caCertificates`: PEM trust anchors can be associated with
one or more `trustDomains`. The reciprocal B02-to-B01 import is required for
mutual TLS because the B01 side must also validate the B02 identity.

Conceptually, the B02 configuration is:

```yaml
meshConfig:
  trustDomain: b02.mesh.test
  trustDomainAliases: []
  caCertificates:
    - pem: |
        # B01 public root certificate or current public trust-anchor set
      trustDomains:
        - b01.mesh.test
```

B01 has the mirror image: its own trust domain plus B02's public root bound to
`b02.mesh.test`. The exact delivery mechanism is implementation-specific and
must be tested with the pinned Istio version.

The exchange procedure must:

1. export public certificates only;
2. record the owning trust domain, certificate fingerprint, validity period,
   source, approver, and intended consumers;
3. verify the fingerprint over an authenticated, independent channel;
4. import the bundle through reviewable configuration;
5. wait for control-plane and data-plane convergence; and
6. prove both successful validation and failure after bundle removal.

Never pool unrelated roots without preserving the binding between a trust
domain and its bundle. A substituted or mis-bound bundle can let one authority
impersonate identities in another trust domain.

### Why this is not SPIFFE Federation

The SPIFFE Federation specification defines authenticated HTTPS bundle
endpoints, endpoint profiles, periodic retrieval, and a federation
relationship lifecycle. This demo performs none of those protocol operations.
It transfers public anchors through an operator-managed workflow and configures
Istio directly, so the honest name is **manual trust-bundle federation**.

The workloads still use SPIFFE-formatted identities issued by Istio CA. That
does not imply that SPIRE is deployed or that the SPIFFE Federation protocol is
running.

SPIRE becomes appropriate when the use case requires capabilities such as:

- automated bundle publication, retrieval, and rotation across trust domains;
- explicit node and workload attestation beyond Istio's Kubernetes service
  account identity issuance;
- workload registration and identity lifecycle across heterogeneous runtimes;
- a SPIFFE Workload API for non-Istio consumers; or
- sustained federation relationships with operational ownership, availability,
  and audit requirements.

Those capabilities add components and lifecycle concerns that do not improve
this focused demo. SPIRE is intentionally out of scope.

## Authentication is not authorization

Importing B01's bundle into B02 means only that B02 can validate identities
issued by B01. It does not grant those identities access.

B02 starts from a default-deny posture and owns every exception. A grant names
the exact foreign principal, destination, and—where a waypoint provides Layer
7 enforcement—the required method and path. For example, B02 may allow:

```text
b01.mesh.test/ns/checkout/sa/checkout
```

It must not thereby allow:

```text
b01.mesh.test/ns/default/sa/default
b01.mesh.test/ns/checkout/sa/debug
b02.mesh.test/ns/checkout/sa/checkout
```

Avoid wildcards when an exact identity is known. Do not use
`trustDomainAliases` to make the B01 principal appear local to B02. The visible
foreign trust domain is an important part of policy review and runtime proof.

Ambient Layer 4 policy is enforced by ztunnel. Layer 7 policy requires a
waypoint and correct policy attachment to the destination resource. The demo
must capture which enforcement point made the decision; merely showing that an
`AuthorizationPolicy` object exists is insufficient.

## Required proof sequence

Use the same B01 caller, B02 destination, request shape, and network route for
each phase. Change only the trust or authorization condition named in the
phase. Use fresh connections—or fresh test pods when necessary—after waiting
for configuration propagation so an existing mTLS session cannot hide a
change.

| Phase | B02 trusts B01 root | B02 allows exact B01 principal | Expected result | Evidence that distinguishes the result |
| --- | --- | --- | --- | --- |
| 1. No imported B01 bundle | No | No | Authentication or TLS failure | Client-side handshake error plus B02-side proxy/gateway evidence of certificate validation failure; no B02 application request |
| 2. Trust only | Yes | No | Authorization denied | B02 enforcement log shows an authenticated B01 principal and policy denial; no B02 application request |
| 3. Exact grant | Yes | Yes | Allowed | Client success, B02 enforcement evidence for the exact principal, and a correlated B02 application response/log |
| 4. Wrong B01 identity | Yes | Only the intended caller | Denied | B02 enforcement log names the wrong authenticated B01 principal and denies it; no B02 application request |
| 5. Revoke grant | Yes | No, after removing the grant | Denied again | Reconciled policy state plus a new B02 denial for the formerly allowed exact principal; no new B02 application request |

Here, **revoke** means revoking the B02 authorization grant. It does not claim
certificate revocation. Removing the B01 bundle is a separate trust-relationship
test and should return the sequence to an authentication/TLS failure after
configuration convergence and connection renewal.

Mutual TLS also requires a reciprocal validation control: with B02's bundle
absent from B01, the B01 client side must fail to validate the B02 identity.
After B02's public bundle is correctly imported, that validation succeeds. A
one-directional B01 bundle import is not sufficient proof of mutual TLS.

### Evidence requirements

For each phase, retain:

- a timestamped request ID shared by client, B02 enforcement point, and B02
  application when the request is allowed;
- client-observed HTTP status, TLS error, or transport error;
- B02 ztunnel, waypoint, or gateway logs that identify the decision layer;
- the authenticated principal as observed by the B02-owned enforcement point;
- the B02 application response and log for successful calls, including a
  stable `cluster=B02` marker and serving pod or instance;
- the active trust-domain, trust-anchor fingerprint, and authorization-policy
  snapshots for that phase; and
- convergence evidence from the relevant Istio proxies or control plane.

A client-visible `200` alone is not sufficient: it could come from a local
stub, retry target, cache, or management component. A client-visible `403`
alone also does not prove authentication succeeded. The evidence must show
whether TLS/authentication or authorization rejected the call and must show
that the successful response came from the B02 workload.

Before claiming that a gateway preserved the caller, record the principal at
the post-gateway B02 policy enforcement point. If only the gateway principal is
visible, document that result and do not attribute the call to the original B01
workload identity.

## Observability boundary

Management observability is optional and read-only. It may aggregate selected
metrics, logs, or traces, but it must not become a shared Istio control plane or
require reciprocal workload-cluster credentials.

Recommended constraints are:

- prefer remote-write, remote-read, or narrowly scoped exporter interfaces over
  broad Kubernetes API credentials;
- use separate read-only credentials for B01 and B02;
- do not copy workload private keys or CA issuer keys into observability
  systems;
- treat SPIFFE IDs, service names, paths, and trace attributes as potentially
  sensitive metadata;
- label data with its source cluster and trust domain; and
- use runtime proxy and application evidence—not a topology graph alone—to
  prove security outcomes.

Central visibility does not imply central trust. A combined dashboard may show
both domains while their identity authorities and policy ownership remain
separate.

## Threats and operational risks

| Risk | Why it matters | Minimum demo control |
| --- | --- | --- |
| Management compromise | GitOps access may change trust or authorization even without CA keys | Separate least-privilege credentials, protected reviews, immutable audit trail, and no root private keys in `mgmt` |
| Root or issuer compromise | Forged identities become valid wherever that authority is trusted | Independent roots, issuer key only in its cluster, root key offline after signing, documented teardown |
| Bundle substitution or mis-binding | A malicious CA could impersonate a foreign trust domain | Out-of-band fingerprint verification and explicit `trustDomains` binding |
| Stale manual bundle | Rotation can cause outage or retain obsolete trust | Record expiry/fingerprint, rehearse overlap and removal, do not claim automation |
| Overbroad authorization | Trust can silently become access | Default deny, exact foreign principal, destination-owned policy, explicit method/path where enforced |
| Gateway identity loss | The B02 service may authorize a gateway instead of the B01 caller | Capture the effective post-gateway principal or narrow the claim |
| Wrong ambient policy attachment | A policy object may exist without governing the intended traffic | Verify ztunnel versus waypoint attachment and observe the actual decision |
| Long-lived connections and retries | Cached sessions can make revocation appear ineffective | Disable or bound retries, renew connections, wait for convergence, correlate every request |
| Observability overreach | Central monitoring can leak data or become de facto administration | Read-only interfaces, metadata minimization, domain labels, separate credentials |
| Version drift | Ambient and policy behavior can change across Istio versions | Pin the demo version and rerun the full proof sequence after upgrades |

Manual exchange is intentionally operationally expensive. That friction is
useful in the demo because it exposes the trust decision, but it is a reason to
adopt automated federation and stronger PKI operations for a sustained
production relationship.

## Claims this demo does not make

The architecture does not claim:

- production PKI, HSM/KMS-backed roots, disaster recovery, or CA high
  availability;
- automated trust-bundle publication, rotation, polling, or revocation;
- immediate invalidation of already issued credentials or established mTLS
  sessions;
- SPIRE node attestation, workload attestation, registration, or identity
  lifecycle management;
- conformance with the SPIFFE Federation protocol;
- a shared Istio mesh, control plane, discovery plane, or root CA;
- reciprocal Kubernetes API administration between B01 and B02;
- that management observability is a security enforcement point; or
- that gateway termination preserves the original workload identity without
  direct runtime evidence.

The generated roots and issuers are demo artifacts. They must not be reused
outside this local environment.

## Implementation checklist

### Boundaries and control

- [ ] Create separate `mgmt`, `B01`, and `B02` Kind clusters.
- [ ] Configure unique B01/B02 mesh IDs, trust domains, cluster names, and
  networks.
- [ ] Run independent `istiod`, CNI, ztunnel, and any waypoints in each
  workload cluster.
- [ ] Keep B01/B02 remote-cluster secrets out of the opposite workload
  cluster.
- [ ] Give management separate, reviewable cluster credentials; do not place
  management in either mesh.

### PKI and trust

- [ ] Generate independent B01 and B02 demo roots outside `mgmt`.
- [ ] Sign one per-cluster Istio CA issuer beneath each local root.
- [ ] Install only the local issuer key in each workload cluster.
- [ ] Exchange public roots only and verify recorded fingerprints out of band.
- [ ] Bind each imported root to its exact foreign trust domain.
- [ ] Leave `trustDomainAliases` empty.
- [ ] Import bundles in both directions for mutual validation.

### Exposure and policy

- [ ] Publish only the intended B02 service through an explicit B02-owned
  endpoint contract.
- [ ] Ensure B01 service location does not require B01 `istiod` to watch the
  B02 Kubernetes API.
- [ ] Establish B02 default-deny policy at the actual ambient enforcement
  point.
- [ ] Add one exact B01 principal grant owned by B02.
- [ ] Constrain destination, port, and Layer 7 operations where supported and
  required.
- [ ] Determine whether the selected exposure path preserves the B01 principal;
  narrow the demo claim if it does not.

### Validation and cleanup

- [ ] Run all five proof phases plus reciprocal B02-server validation.
- [ ] Capture configuration, proxy, client, and B02 application evidence with
  correlated request IDs.
- [ ] Prove the wrong B01 identity is denied.
- [ ] Revoke the authorization grant and prove denial on a fresh connection.
- [ ] Remove the foreign trust bundle and prove authentication fails again.
- [ ] Verify `mgmt` did not carry application traffic or hold either root key.
- [ ] Destroy demo roots, issuer keys, cluster credentials, and generated
  runtime secrets during teardown.

## References

- [Istio deployment models: identity, trust, and multiple
  meshes](https://istio.io/latest/docs/ops/deployment/deployment-models/)
- [Istio global mesh options: `trustDomain`, `trustDomainAliases`, and
  `caCertificates`](https://istio.io/latest/docs/reference/config/istio.mesh.v1alpha1/)
- [Istio plug-in CA certificates and CA
  hierarchy](https://istio.io/latest/docs/tasks/security/cert-management/plugin-ca-cert/)
- [Istio ambient data plane and identity
  enforcement](https://istio.io/latest/docs/ambient/architecture/data-plane/)
- [Istio ambient control plane](https://istio.io/latest/docs/ambient/architecture/control-plane/)
- [Istio `AuthorizationPolicy`
  reference](https://istio.io/latest/docs/reference/config/security/authorization-policy/)
- [SPIFFE Trust Domain and Bundle
  specification](https://spiffe.io/docs/latest/spiffe-specs/spiffe_trust_domain_and_bundle/)
- [SPIFFE Federation
  specification](https://spiffe.io/docs/latest/spiffe-specs/spiffe_federation/)
- [SPIRE concepts: registration and
  attestation](https://spiffe.io/docs/latest/spire-about/spire-concepts/)
