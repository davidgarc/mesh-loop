# Mesh Loop canonical implementation specification

Status: **approved implementation target; not yet implemented**

Date: 2026-08-02

Authority: this document is the canonical specification for the next Mesh Loop
architecture. If an older decision report, spike, demo document, or manifest
conflicts with it, this document controls the implementation target. Changes to
the locked architecture require a new decision record and owner approval.

## 1. Executive decision

Mesh Loop will move to a five-Kind-cluster target:

- `mgmt` hosts GitOps, the portal, and evidence services only. It carries no
  application traffic and holds no B01 or B02 root or issuer private key.
- `b01-a` and `b01-b` form the B01 Istio sidecar multicluster mesh.
- `b02-a` and `b02-b` form the B02 Istio sidecar multicluster mesh.
- B01 and B02 have different mesh IDs, SPIFFE trust domains, root CAs,
  per-cluster intermediate issuers, and Istio CA instances.
- Normal Istio sidecar multicluster discovery and routing is permitted inside a
  business domain only: B01-to-B01 and B02-to-B02.
- The first cross-domain direction is B01 to B02. A B01 workload sidecar
  establishes end-to-end workload mTLS with a B02 workload sidecar through a
  B02 east-west Gateway on port `15443` using `AUTO_PASSTHROUGH`. The Gateway
  inspects SNI and forwards TCP; it does not terminate or re-originate the
  workload connection.
- B02 authenticates the original B01 workload SPIFFE identity at the B02
  destination sidecar. B02 then applies B02-owned default-deny and an exact
  foreign-principal allow. Authentication never implies authorization.
- Only public roots cross the domain boundary. Each root is bound to its named
  foreign domain with `MeshConfig.caCertificates[*].trustDomains`.
- Relevant Istiod deployments set `ISTIO_MULTIROOT_MESH=true`. Every workload
  sidecar participating in federation sets `PROXY_CONFIG_XDS_AGENT=true`.
- Reverse B02-to-B01 traffic is not part of the first grant. It needs a separate
  B01-owned service export, route, policy, approval, and acceptance run even
  though the public roots are exchanged bilaterally.

The historical `mgmt`/`east`/`west` ambient demo is retired and is not an
intermediate state, rollback target, or release gate. Target implementation is
profile-isolated and must not convert retained legacy `east`/`west` artifacts
in place. Their eventual removal is a separate, explicitly approved retirement
operation after the five-cluster target is proven.

## 2. Decision and evidence boundary

Three states must remain visibly different:

| State | What is true | What is not true |
| --- | --- | --- |
| Retired historical demo | The repository at `2228362abe9a8c14995b299fffe6e5f58bae6c56` implements a three-cluster ambient demo with `mgmt`, `east`, and `west`. | It is not B01/B02 federation, not the five-cluster target, and not a release or rollback gate. |
| Spike 4 feasibility proof | A disposable Istio `1.30.3` / Kubernetes `1.35.0` two-cluster fixture preserved the exact B01 workload principal through B02 `AUTO_PASSTHROUGH :15443`; its validator passed `33/33`. | It is not current product implementation, five-cluster proof, lifecycle proof, portal proof, or an upgrade guarantee. |
| Target implementation | This document defines the approved five-cluster architecture, gates, ownership, and file layout. | It is not complete until every required runtime and operational gate records accepted evidence. |

The pre-Spike-4 [federation decision report](https://github.com/davidgarc/mesh-loop/blob/3c7cedb4ee9c214a303029d74c9ef720d750dafb/docs/decisions/0007-mesh-loop-federation-spike-decision-report.md)
remains authoritative evidence for the negative ambient results and the
identity-changing semantics of a terminating gateway. Its earlier recommendation
to choose a terminating gateway preceded Spike 4 and is superseded for the
implementation target by this specification.

The exact Spike 4 source artifacts are retained in Git commit
`b0c52b109b36c4e3d772c4a86b703903ba9954cd`:

- [architecture](https://github.com/davidgarc/mesh-loop/blob/b0c52b109b36c4e3d772c4a86b703903ba9954cd/spikes/sidecar-cross-trust-domain/ARCHITECTURE.md)
- [results](https://github.com/davidgarc/mesh-loop/blob/b0c52b109b36c4e3d772c4a86b703903ba9954cd/spikes/sidecar-cross-trust-domain/RESULTS.md)
- [deterministic validator](https://github.com/davidgarc/mesh-loop/blob/b0c52b109b36c4e3d772c4a86b703903ba9954cd/spikes/sidecar-cross-trust-domain/validate-evidence.sh)

The decisive Spike 4 sequence was:

| State | Observed result |
| --- | --- |
| No foreign bundle | TLS failure surfaced as `503`; B02 application was not reached. |
| Bound public roots, no exact allow | Authenticated request reached B02 policy and was denied with `403`. |
| Exact B01 principal allowed | B02 returned `200` and logged the original B01 workload principal. |
| Sibling B01 service account | B02 returned `403`. |
| Exact allow revoked and xDS converged | The original caller returned to `403`. |

The proof principal was
`spiffe://b01.sidecar.mesh.local/ns/caller/sa/b01-caller`. Target identities use
the canonical names in section 5; the spike name is evidence provenance, not a
target naming requirement.

## 3. Locked invariants

An implementation is non-conforming if it violates any invariant below.

1. All four workload clusters use Istio sidecars. No target namespace uses
   ambient enrollment, ztunnel, or waypoints.
2. `mgmt` is not a workload mesh member, runs no sample application, is absent
   from application service discovery, and is never on an application data
   path.
3. `mgmt`, source Git, runtime Git, portal storage, and evidence storage contain
   no workload root private key, intermediate private key, `cacerts` issuer key,
   or cross-domain mesh-discovery kubeconfig.
4. B01 and B02 do not share a mesh ID, trust-domain name, root key, root
   certificate, intermediate, or Istio CA issuer secret.
5. B01's two clusters share the B01 identity domain and root hierarchy; B02's
   two clusters share the B02 identity domain and root hierarchy. Each workload
   cluster has its own intermediate and issuer key.
6. Remote Kubernetes API credentials used by Istio discovery never cross the
   B01/B02 boundary. B01 credentials can connect only `b01-a` and `b01-b`; B02
   credentials can connect only `b02-a` and `b02-b`. Argo CD management
   credentials on `mgmt` are a separate GitOps concern and do not become Istio
   remote secrets.
7. Cross-domain trust uses bilateral public-root exchange with explicit
   `MeshConfig.caCertificates[*].trustDomains` bindings. Trust bundles are not
   pooled without their domain binding.
8. `trustDomainAliases`, shared roots, shared trust domains, JWT or identity
   translation, gateway-identity authorization, terminating federation
   gateways, and ambient federation are prohibited.
9. The cross-domain `15443` listener is SNI/TCP pass-through. It has no
   `DownstreamTlsContext`, listener certificate, client-validation SDS secret,
   or HTTP filter chain.
10. B02 owns the exported service, `STRICT` peer authentication, default-deny,
    exact B01-principal allow, revocation, and the evidence that those controls
    are effective.
11. A public trust bundle establishes who can be authenticated. Only a
    destination-owned exact-principal policy establishes who can access a
    workload.
12. A reverse flow is denied or unroutable until B01 explicitly creates and
    accepts a separate reverse grant.

## 4. Terms and state model

| Term | Canonical meaning |
| --- | --- |
| Business domain | The independent security and authorization boundary: B01 or B02. |
| Mesh ID | Istio multicluster membership identifier. Both clusters in one business domain share it; B01 and B02 do not. |
| SPIFFE trust domain | The URI authority in `spiffe://<trust-domain>/...`; it is an identity namespace, not a synonym for a root CA. |
| Root | Offline trust anchor for one business domain. Its private key never enters a cluster or Git. |
| Intermediate / Istio CA issuer | Per-workload-cluster issuer beneath the domain root. Only that cluster holds its issuer private key. |
| Public bundle | Public root certificate plus its explicit named trust-domain binding. It authenticates chains; it grants no access. |
| In-domain multicluster | Normal sidecar multicluster behavior within B01 or within B02, including same-domain remote discovery. |
| Federation export | A B02-owned declaration that a B02 service may be addressed from B01. It does not grant a caller access. |
| Federation grant | A B02-owned exact `source.principals` allow from one B01 SPIFFE ID to one selected B02 workload. |
| `AUTO_PASSTHROUGH` | A Gateway TLS mode that uses encoded SNI to select an upstream cluster while forwarding the workload TLS connection unchanged. |
| Desired | Versioned Git intent: bundle version, service import/export, or authorization policy. |
| Reconciled | Argo CD and Istio report the desired revision applied. |
| Effective | Runtime SDS, Envoy listeners/clusters/RBAC, and live probes demonstrate the intended behavior. |
| Platform proof | The complete five-cluster runtime matrix through revoke and cleanup, accepted before any portal federation work. |

Desired, reconciled, and effective are separate states. A Git commit, an Argo CD
`Synced` status, or a rendered manifest cannot substitute for effective runtime
evidence.

## 5. Target topology and identity

### 5.1 Canonical identities

| Cluster | Role | Mesh ID | Trust domain | Issuer | Application traffic |
| --- | --- | --- | --- | --- | --- |
| `mgmt` | Argo CD, runtime Git, portal, evidence index | none | none | none | prohibited |
| `b01-a` | B01 workload primary, network A | `b01-mesh` | `b01.mesh.local` | `b01-a-ca` under B01 root | B01-local and approved B01-to-B02 source |
| `b01-b` | B01 workload primary, network B | `b01-mesh` | `b01.mesh.local` | `b01-b-ca` under B01 root | B01-local and approved B01-to-B02 source |
| `b02-a` | B02 workload primary, network A | `b02-mesh` | `b02.mesh.local` | `b02-a-ca` under B02 root | B02-local and B02 federation destination |
| `b02-b` | B02 workload primary, network B | `b02-mesh` | `b02.mesh.local` | `b02-b-ca` under B02 root | B02-local and B02 federation destination |

The first acceptance identity pair is:

```text
caller: spiffe://b01.mesh.local/ns/checkout/sa/checkout
callee: spiffe://b02.mesh.local/ns/pricing/sa/pricing
```

The denial control uses a different B01 service account, for example:

```text
spiffe://b01.mesh.local/ns/checkout/sa/checkout-sibling
```

The `pricing` response must name its serving cluster. The federation proof must
use a B02-only hostname so a local B01 endpoint cannot create a false success.

### 5.2 Topology

```mermaid
flowchart LR
    operator(["Operator / browser"])

    subgraph M["Kind: mgmt — control only"]
        git[("Runtime Git")]
        argo["Argo CD"]
        portal["Portal"]
        evidence["Evidence index"]
    end

    subgraph B01["B01 — meshID b01-mesh — TD b01.mesh.local"]
        B01A["Kind: b01-a<br/>istiod + sidecars"]
        B01B["Kind: b01-b<br/>istiod + sidecars"]
        B01A <-->|"normal in-domain sidecar multicluster"| B01B
    end

    subgraph B02["B02 — meshID b02-mesh — TD b02.mesh.local"]
        B02A["Kind: b02-a<br/>istiod + sidecars<br/>AUTO_PASSTHROUGH :15443"]
        B02B["Kind: b02-b<br/>istiod + sidecars<br/>AUTO_PASSTHROUGH :15443"]
        B02A <-->|"normal in-domain sidecar multicluster"| B02B
    end

    operator --> portal
    portal --> git
    git --> argo
    argo -. "management reconciliation only" .-> B01A
    argo -. "management reconciliation only" .-> B01B
    argo -. "management reconciliation only" .-> B02A
    argo -. "management reconciliation only" .-> B02B
    B01A == "end-to-end workload mTLS through B02 pass-through gateway" ==> B02A
    B01B == "same approved direction" ==> B02B
    B02A -- "no reverse grant; probe must fail" --x B01A
```

No application edge enters `mgmt`. The dashed Argo CD edges are management API
connections and must never be reused as Istio discovery or federation
credentials.

### 5.3 PKI custody

```mermaid
flowchart TB
    B01R["Offline B01 root<br/>private key outside all clusters"]
    B02R["Offline B02 root<br/>private key outside all clusters"]
    B01IA["b01-a intermediate<br/>key only in b01-a"]
    B01IB["b01-b intermediate<br/>key only in b01-b"]
    B02IA["b02-a intermediate<br/>key only in b02-a"]
    B02IB["b02-b intermediate<br/>key only in b02-b"]
    B01WA["b01-a workload SVIDs"]
    B01WB["b01-b workload SVIDs"]
    B02WA["b02-a workload SVIDs"]
    B02WB["b02-b workload SVIDs"]

    B01R --> B01IA --> B01WA
    B01R --> B01IB --> B01WB
    B02R --> B02IA --> B02WA
    B02R --> B02IB --> B02WB
    B01R -. "public certificate only, bound to b01.mesh.local" .-> B02WA
    B01R -. "public certificate only, bound to b01.mesh.local" .-> B02WB
    B02R -. "public certificate only, bound to b02.mesh.local" .-> B01WA
    B02R -. "public certificate only, bound to b02.mesh.local" .-> B01WB
```

For the local Kind implementation, bootstrap may generate root keys into a
mode-`0700`, ignored host directory under `.demo/federation/pki/`. Root keys stay
offline there. Bootstrap creates one intermediate per workload cluster, installs
only that intermediate issuer material into the corresponding cluster, and
never sends private material through `mgmt`, Git, portal APIs, logs, or evidence.
Production-grade custody is a later environment concern; it may replace local
generation without changing the identity and ownership model.

### 5.4 Discovery and credential boundaries

Within B01, `b01-a` and `b01-b` exchange the normal Istio remote discovery
credentials required by the selected supported sidecar multicluster topology.
Within B02, `b02-a` and `b02-b` do the same. There are no B01 credentials in a
B02 control plane and no B02 credentials in a B01 control plane.

B01 learns the cross-domain destination from an explicit, GitOps-managed import
containing the B02-only service identity, encoded SNI, server SPIFFE SAN, and B02
Gateway endpoints. B01 does not query a B02 Kubernetes API. B02 owns the matching
export. Export/import reconciliation must fail closed when either declaration is
missing, mismatched, stale, or unaccepted.

### 5.5 Cross-domain data flow

```mermaid
sequenceDiagram
    participant App1 as B01 checkout app
    participant S1 as B01 checkout sidecar
    participant GW2 as B02 AUTO_PASSTHROUGH :15443
    participant S2 as B02 pricing sidecar
    participant App2 as B02 pricing app

    App1->>S1: HTTP request
    S1->>S1: select explicit B02 import and exact B02 SAN
    S1->>GW2: end-to-end ISTIO_MUTUAL with encoded SNI
    Note over S1,S2: TLS peers are the B01 and B02 workload sidecars
    GW2->>GW2: inspect SNI and TCP-forward; do not terminate TLS
    GW2->>S2: unchanged workload TLS stream
    S2->>S2: authenticate b01.mesh.local chain and exact URI
    S2->>S2: B02 default-deny, then exact-principal allow
    S2->>App2: deliver only when both checks pass
    App2-->>S1: B02-only response with serving-cluster marker
```

The effective configuration must show all of the following together:

- `ISTIO_MULTIROOT_MESH=true` on Istiod in all workload clusters that distribute
  the bound foreign roots;
- `PROXY_CONFIG_XDS_AGENT=true` on every source and destination workload
  sidecar used for federation;
- B01 `caCertificates`: B02 public root bound only to `b02.mesh.local`;
- B02 `caCertificates`: B01 public root bound only to `b01.mesh.local`;
- B01 outbound `ISTIO_MUTUAL`, encoded service SNI, workload SDS `ROOTCA`, and
  exact B02 callee SAN;
- B02 inbound trust-domain matcher containing `b01.mesh.local`;
- B02 `STRICT` mTLS, empty `ALLOW` default-deny, and a separate exact-principal
  `ALLOW`; and
- B02 Gateway `15443` with `tls_inspector` and `tcp_proxy`, and without a
  downstream TLS context.

## 6. Non-goals and prohibited shortcuts

The first implementation does not include:

- ambient mode, ztunnel, waypoint proxies, or an ambient/sidecar hybrid workload
  mesh;
- changing or extending the existing three-cluster ambient demo;
- SPIFFE Federation protocol, SPIRE, a bundle endpoint, or workload attestation
  beyond Istio's workload certificates;
- a shared B01/B02 root, mesh ID, trust domain, issuer, or Kubernetes API
  discovery credential;
- `trustDomainAliases` or any configuration that makes B01 and B02 identities
  equivalent;
- JWT, OIDC, signed-assertion, header, or principal translation;
- a terminating gateway or policy that authorizes a gateway identity in place
  of the original workload;
- dynamic arbitrary service discovery across the business boundary;
- B02-to-B01 access in the initial grant;
- portal-driven key generation, key custody, direct `kubectl apply`, or a portal
  claim that `Synced` means runtime access works; or
- a production availability, scale, compliance, or supported-version claim based
  only on the local Kind implementation.

## 7. Implementation strategy and target recovery

The target is a separate repository profile with separate lifecycle commands,
GitOps roots, evidence paths, and acceptance tests:

- existing `make up`, `make demo`, and ambient phase acceptance behavior is
  retired historical behavior and is never invoked by target acceptance;
- existing `infra/kind/{mgmt,east,west}.yaml`, ambient manifests, ztunnel and
  waypoint configuration, demos, and phase tests are not target dependencies;
- new commands use a `federation-*` prefix and target only the five canonical
  cluster names;
- preflight tolerates retained retired-demo `east`/`west` clusters but refuses
  a non-target `mgmt`, because it collides with the canonical target name;
- teardown resolves and prints the exact five targets before deleting them and
  never invokes legacy `down` or `nuke` targets; and
- the target Git SHA plus pre/post non-target Kind and Docker-network inventory
  are captured in every release evidence set.

Recovery means restore the previous accepted target revision or remove and
recreate only the target profile from its pinned source. It does not mean
partially converting sidecars back to ambient or restoring shared trust inside a
failed target runtime. If an interrupted, now-retired rehearsal created a
non-target `mgmt`, that run-owned collision may be removed before target startup;
retained `east`/`west` artifacts remain untouched until separately approved
retirement cleanup.

## 8. Ordered work packages, dependencies, and gates

No package may begin until its dependency gate is accepted. A rollback gate is
a mandatory stop condition, not an invitation to weaken an invariant.

| WP | Deliverable | Depends on | Exit evidence | Stop / rollback gate | Accountable owner |
| --- | --- | --- | --- | --- | --- |
| 0 | Freeze target inputs and inventory the clean-room boundary. | none | Target SHA, five-cluster target names, pinned versions, and pre-run non-target cluster/network inventory. | Any uncommitted target source, ambiguous target ownership, or unavailable pinned input: stop; do not build target. | Release/QA |
| 1 | Add isolated five-cluster profile and control-only `mgmt`. | WP0 | Exact target cluster inventory; `mgmt` has GitOps/evidence only; all lifecycle targets are scope-safe. | Any target command mutates retained `east`, `west`, or unrelated paths/state: remove only the target profile and investigate. | Platform |
| 2 | Establish separate B01/B02 PKI and key custody. | WP1 | Distinct fingerprints, four verified intermediate chains, issuer-secret placement, secret scan proving `mgmt`/Git contain no private key. | Shared key/root, private key on `mgmt`/Git, or unverifiable chain: destroy disposable target PKI and recreate; do not continue. | PKI/Security |
| 3 | Install sidecar-only, two-cluster multicluster meshes inside each domain. | WP2 | Same-domain cross-cluster calls succeed for B01 and B02; exact workload IDs persist; no ambient components; remote-secret boundary scan passes. | Any cross-domain remote secret, ambient component, wrong trust domain, or same-domain identity loss: tear down target and fix profile. | Mesh Platform |
| 4 | Add bilateral bound public roots, B02 exports/Gateways, and B01 imports. | WP3 | Desired/reconciled/effective bundle fingerprints; exact import/export match; B02 Gateways are pass-through; no-bundle call fails TLS. | SDS lacks the foreign root, a root is unbound/aliased, Gateway terminates TLS, or B01 uses B02 API discovery: remove import and foreign bundles, confirm local-only roots, stop. | Mesh Platform + PKI/Security |
| 5 | Add B02-owned authorization and run the full five-cluster proof. | WP4 | Trust-only `403`, exact-principal `200`, sibling `403`, revoke `403`, reverse denied, both B02 clusters identified, cleanup inventory matches. This is the **PLATFORM-PROVEN** milestone. | Wrong principal succeeds, exact principal is not observed at B02, revocation remains stale after bounded convergence, or destination proof is ambiguous: delete exact allow, remove import/bundles, stop. | B02 Service Owner + Release/QA |
| 6 | Prove bundle/intermediate rotation, emergency revocation, upgrade, and recovery. | WP5 | Overlap rotation and removal evidence; one-cluster-at-a-time issuer rotation; version-skew matrix; rollback rehearsal. | Any rotation or upgrade creates an unbounded allow, identity substitution, or unrecoverable outage: restore previous desired revision and trust overlap, or recreate target; no portal work. | PKI/Security + Mesh Platform + Release/QA |
| 7 | Add the narrow portal workflow. | WP6 | Portal shows desired/reconciled/effective separately, exact identities/fingerprints/revisions, owner approvals, probes, and revoke. API/build/E2E and live mesh tests pass. | Portal can bypass B02 ownership, handle private keys, claim success without effective proof, or create reverse access: disable/remove the federation feature and retain direct GitOps operation. | Portal + B02 Service Owner |
| 8 | Release and document target recovery. | WP7 | Full target-only clean-room run, retained evidence index, runbook, validator result, and owner sign-off. | Any required evidence is missing or version/environment differs from the accepted matrix: do not promote the target. | Product/Architecture + Release/QA |

### 8.1 Package-specific requirements

WP1 selects exact pinned Kind, Kubernetes, Istio, Gateway API, Argo CD, and
supporting versions. Spike versions are inputs to compatibility testing, not
automatic target pins. Cluster and Docker network names must be deterministic.

WP2 performs all private-key operations outside `mgmt`. Root keys sign four
cluster-specific intermediates and then remain offline. Workload clusters hold
only their own issuer key and chain. Evidence stores public fingerprints and
chain verification, never secret contents.

WP3 proves ordinary sidecar multicluster independently in B01 and B02 before any
foreign root exists. The same-domain test includes local and remote endpoints,
remote-service discovery, mTLS identity, and loss-of-one-cluster behavior.

WP4 first proves failure with local roots only. Only then does it reconcile the
bilateral public roots, explicit B02 export, B01 import, server SAN pin, and B02
pass-through Gateways. It records SDS and Envoy effective state before policy is
added.

WP5 uses a B02-only service and a cluster-marked response. It runs callers from
both B01 clusters and reaches destinations in both B02 clusters. Revocation
probes wait for the exact principal to disappear from the effective B02 listener
before asserting `403`; a stale `200` during convergence is recorded as timing
evidence and is never accepted as the final state.

WP6 is operational proof, not documentation alone. Portal work is gated on its
completion so the UI does not get ahead of the trust lifecycle it represents.

## 9. Concrete repository file map

Target implementation should use the following additive layout. Exact filenames
are part of the specification; a structural change needs architecture-owner
review because scope-safe lifecycle and evidence checks depend on them.

```text
docs/
  README.md
  mesh-loop-implementation-spec.md
  federation-runbook.md
  evidence/federation/<run-id>/summary.md

infra/kind/federation/
  mgmt.yaml
  b01-a.yaml
  b01-b.yaml
  b02-a.yaml
  b02-b.yaml

infra/bootstrap/federation/
  00-preflight.sh
  10-kind.sh
  20-pki.sh
  30-gitops.sh
  40-in-domain-remote-secrets.sh
  50-public-bundles.sh
  60-b02-export-b01-import.sh
  70-evidence.sh
  status.sh
  down.sh

gitops/federation/
  argocd/root-app.yaml
  argocd/appsets/platform.yaml
  argocd/appsets/apps.yaml
  argocd/appsets/policies.yaml
  platform/mgmt/
  platform/b01-a/
  platform/b01-b/
  platform/b02-a/
  platform/b02-b/
  domains/b01/mesh-config/
  domains/b02/mesh-config/
  federation/b01-to-b02/public-bundles/
  federation/b01-to-b02/b02-export/
  federation/b01-to-b02/b01-import/
  federation/b01-to-b02/b02-authorization/

tests/federation/
  static.sh
  topology.sh
  pki-boundaries.sh
  in-domain-multicluster.sh
  b01-to-b02.sh
  rotation.sh
  upgrade.sh
  cleanup.sh
  validate-evidence.sh
```

Private key material and rendered secret manifests are runtime-only:

```text
.demo/federation/pki/                 # private; ignored; never collected
.demo/federation/rendered/            # scoped runtime render; ignored
.demo/federation/evidence/<run-id>/   # raw evidence; ignored and sanitized
```

Public-root templates may be rendered into runtime Git because public roots are
not secret. Every render must carry a bundle version, SHA-256 fingerprint, trust
domain, source, and validity interval. No template or render may contain a
private-key PEM block.

Portal changes are reserved for WP7 and stay in the existing application paths:

```text
portal/api/portal_api/models.py
portal/api/portal_api/schemas.py
portal/api/portal_api/routers/trust_relationships.py
portal/api/portal_api/routers/access_requests.py
portal/api/tests/test_trust_relationships.py
portal/api/tests/test_access_requests.py
portal/web/src/types.ts
portal/web/src/api.ts
portal/web/src/App.tsx
portal/web/tests/e2e/federation-access.spec.ts
```

The future Makefile exposes only orchestration entry points such as
`federation-up`, `federation-status`, `federation-acceptance`,
`federation-down`, and `federation-nuke`. It must delegate to the scoped scripts
above and must not reuse destructive legacy-demo targets.

## 10. CI and runtime acceptance matrix

### 10.1 Required CI/static gates

| ID | Gate | Required assertion |
| --- | --- | --- |
| C01 | Change scope | A target implementation change names its work package; docs-only changes touch docs/indexes only; generated/private files are absent. |
| C02 | Render/lint | Shell, YAML, Kubernetes schema, Kustomize/Helm renders, Markdown links, Mermaid blocks, and `git diff --check` pass. |
| C03 | Exact topology | Render contains exactly `mgmt`, `b01-a`, `b01-b`, `b02-a`, `b02-b` for the target profile. |
| C04 | Sidecar-only | No target namespace has ambient labels; no ztunnel or waypoint resource renders; selected workloads require an `istio-proxy` sidecar. |
| C05 | Identity separation | B01/B02 mesh IDs and trust domains differ; per-domain roots differ; per-cluster issuer references differ. |
| C06 | Key custody | No private-key PEM, `cacerts` issuer key, or workload CA Secret renders into `mgmt`, source Git, runtime Git, portal data, or evidence. |
| C07 | Credential boundary | Istio remote secrets form only B01-a/B01-b and B02-a/B02-b pairs; zero remote secrets cross domains. |
| C08 | Trust binding | Bilateral `caCertificates` entries bind one public root to exactly one foreign trust domain; `trustDomainAliases` is absent. |
| C09 | Required flags | Relevant Istiod renders `ISTIO_MULTIROOT_MESH=true`; every federation source/destination sidecar renders `PROXY_CONFIG_XDS_AGENT=true`. |
| C10 | Gateway semantics | B02 `15443` is `AUTO_PASSTHROUGH`; no terminating credential, HTTP route, or downstream TLS context is configured. |
| C11 | Authorization ownership | B02 export targets have `STRICT` mTLS, empty-ALLOW default-deny, and a separate allow containing one full B01 principal. Wildcards fail policy checks. |
| C12 | Directionality | Initial manifests contain B01 imports and B02 exports only; no B02 import, B01 export, or B01 reverse allow exists. |
| C13 | Evidence contract | Validator assertions cover all runtime rows below and reject missing, stale, ambiguous, or secret-bearing artifacts. |

CI success is necessary but cannot promote the target. The runtime matrix is the
semantic gate.

### 10.2 Required live five-cluster gates

| ID | State / action | Expected result | Required effective evidence |
| --- | --- | --- | --- |
| R01 | Clean target start | Exactly five target clusters and the intended target networks appear; tolerated non-target inventory is recorded but is not acceptance evidence. | Pre/post non-target inventory, target cluster UIDs, node readiness, pinned versions. |
| R02 | `mgmt` inspection | No application, Istio CA, workload issuer key, mesh remote secret, or app data path exists. | Workload/Secret inventory and network trace or proxy access evidence. |
| R03 | PKI inspection | B01 and B02 roots differ; four intermediates validate only to their domain root; workload URI SANs match canonical domains. | Public fingerprints, `openssl verify`, sanitized leaf SAN output. |
| R04 | B01 in-domain call | B01 caller reaches local and remote B01 endpoint with the original B01 identity. | Destination cluster markers and destination-side peer identity. |
| R05 | B02 in-domain call | B02 caller reaches local and remote B02 endpoint with the original B02 identity. | Destination cluster markers and destination-side peer identity. |
| R06 | Credential inspection | No cross-domain Istio remote API credential exists. | Secret names/labels and control-plane discovery inventory, without secret data. |
| R07 | No foreign bundle | B01-to-B02 fails at TLS and B02 app is not reached. | One local SDS root per side, `503`/TLS error, unchanged B02 app log. |
| R08 | Bundles, no exact allow | B01-to-B02 authenticates but B02 denies `403`. | Two-domain effective SDS roots, B02 peer = exact B01 principal, RBAC deny. |
| R09 | Exact allow | Only the canonical B01 caller receives `200`. | B02-only body, serving-cluster marker, B02 sidecar peer identity, exact RBAC filter. |
| R10 | Sibling identity | B01 sibling receives `403`. | Sibling leaf SAN and B02 RBAC denial. |
| R11 | Both B01 sources | Approved identity from `b01-a` and `b01-b` succeeds without identity change. | Source/destination cluster matrix and the same full SPIFFE principal. |
| R12 | Both B02 destinations | Accepted calls reach `b02-a` and `b02-b`; loss of one destination does not select a B01-local endpoint. | Cluster-marked bodies, endpoint/config dump, bounded failure/failover result. |
| R13 | Gateway inspection | `15443` is pass-through on both B02 gateways. | `tls_inspector`, encoded SNI match, `tcp_proxy`; no `DownstreamTlsContext` or listener SDS credential. |
| R14 | Revoke | After effective listener convergence, the original caller returns `403`. | Desired deletion, Argo revision, principal absent from listener, final denial. |
| R15 | Reverse probe | B02-to-B01 is denied or unroutable. | No B01 export/import pair and no reverse policy; negative probe result. |
| R16 | Target-only clean-room replay | The exact target is nuked and P0-P6 are reproduced from the pinned source into the retained secure-revoked state. | Target lifecycle manifest passes; pre/post non-target inventories match; validator reports zero missing or unknown required evidence. |

Every live row is blocking. Retries may wait for a documented bounded
reconciliation interval, but they may not rewrite policy, relax identity, add an
alias, or substitute gateway identity to obtain green output.

## 11. Portal sequencing and contract

Portal federation work begins only after WP6 is accepted. The platform must
remain fully operable through GitOps and the acceptance scripts without the
portal.

The first portal journey is deliberately narrow:

1. Select the B01 source application and B02 destination application. Display
   their complete SPIFFE IDs, clusters, domains, owners, and selected service.
2. Show the trust relationship separately from access. Display public bundle
   fingerprints, versions, validity, Git revision, Argo reconciliation, and
   effective SDS evidence.
3. Let the B01 owner request one direction and let the B02 service owner approve
   one exact B01 principal for one B02 workload. Security/PKI approval governs
   bundle lifecycle; it does not approve workload access.
4. Commit desired import/export and authorization state to runtime Git. The
   portal never applies resources directly and never handles private keys.
5. Show desired, reconciled, and effective state independently. Effective
   success requires the accepted live probe and B02-observed original identity.
6. Revoke the exact allow, wait for effective listener convergence, and show the
   final `403`. Keep bundle removal as a separate relationship-level operation.

The portal may summarize R07 through R14 but may not manufacture or replace
their evidence. It must not offer reverse access as a checkbox on the same grant;
reverse is a new request owned by B01 as destination.

## 12. Rotation, revocation, and upgrade requirements

### 12.1 Public-root rotation

Root rotation is per business domain and uses an overlap window:

1. Record old/new fingerprints, validity, bundle version, owner, and change
   revision.
2. Add the new public root with the same explicit trust-domain binding to every
   validator before any new-root leaf is issued.
3. Prove the new root is effective in workload SDS and inbound trust-domain
   matchers while the old path still passes.
4. Issue new per-cluster intermediates under the new domain root, one workload
   cluster at a time, and rotate workloads until all active leaves use the new
   chain.
5. Run R07 through R15 across the mixed-chain window and again after all leaves
   move.
6. Wait at least the maximum old leaf lifetime plus bounded propagation, prove
   no old chain remains, then remove the old public root from local and foreign
   bundles.
7. Re-run the matrix, archive public evidence, and destroy retired private
   material according to the key-custody runbook.

Never rotate B01 and B02 roots simultaneously. Never combine root rotation with
an Istio or Kubernetes upgrade.

### 12.2 Intermediate rotation

Each workload-cluster issuer rotates independently. Install the new chain and
issuer in one cluster, restart/reconcile its Istio CA as required, force or wait
for representative leaf renewal, prove same-domain and cross-domain behavior,
then advance to the second cluster. Failure restores the prior issuer secret and
rolls affected workloads only; it does not change a trust-domain name.

### 12.3 Authorization and relationship revocation

Authorization revocation removes the exact B02 allow and is complete only when
the principal is absent from the effective listener and the final probe is
`403`. Emergency relationship revocation additionally removes B01's root from
B02, B02's root from B01, and the import/export; it must make the path fail at
authentication/routing even if a stale authorization object remains.

### 12.4 Upgrade gate

Before any Kind, Kubernetes, Istio, Envoy, Gateway API, or Argo CD change:

- pin the proposed versions and image digests;
- verify upstream support for the exact version combination;
- verify that `ISTIO_MULTIROOT_MESH`, `PROXY_CONFIG_XDS_AGENT`,
  `MeshConfig.caCertificates.trustDomains`, `AUTO_PASSTHROUGH`, and full
  `source.principals` semantics still exist;
- run the full matrix on a disposable clone, including a supported mixed-version
  step with one canary workload cluster per domain;
- inspect effective SDS, outbound SAN/SNI, inbound trust matchers, RBAC, and
  Gateway listener instead of relying on rendered equivalence; and
- rehearse downgrade or clean recreation before promotion.

Removal, renaming, default changes, or maturity changes in either required flag
trigger architecture review. A successful Spike 4 run on Istio `1.30.3` is not
an evergreen compatibility guarantee.

## 13. Evidence contract

Each run has an immutable ID and a sanitized summary at
`docs/evidence/federation/<run-id>/summary.md`. Raw output stays under the ignored
`.demo/federation/evidence/<run-id>/` directory for local review. The summary
records:

- target Git SHA, dirty-state check, work package, operator, date,
  timezone, host architecture, and exact tool/image versions;
- pre/post Kind cluster and Docker network inventories;
- cluster UIDs, mesh IDs, networks, trust domains, and control-plane revisions;
- public root fingerprints, public certificates, validity intervals, bundle
  versions, and intermediate-to-root verification;
- sanitized workload leaf URI SANs and effective SDS root fingerprints before
  and after exchange;
- the exact import/export, SNI, B02 server SAN, and endpoint/gateway selection;
- B02 `15443` listener proof and explicit absence of termination context;
- B02 inbound trust-domain matchers and exact RBAC principal;
- timestamped request status/body, source cluster, destination cluster, and
  B02-observed peer for every runtime matrix row;
- desired Git revision, Argo CD reconciled revision/health, effective xDS
  revision or convergence observation, and probe time for grant and revoke;
- remote-secret boundary inventory, `mgmt` private-key/application absence, and
  reverse-direction denial; and
- validator output with an assertion count and zero unknown/missing required
  artifacts.

Evidence collection must reject or redact private keys, Kubernetes bearer
tokens, kubeconfigs, passwords, session cookies, and complete Secret data. A
green validator proves only the assertions it names; the summary lists any
unavailable optional evidence and never turns it into a pass.

## 14. Risks, controls, and owners

| Risk | Consequence | Required control / gate | Accountable owner |
| --- | --- | --- | --- |
| Default-off multi-root/XDS-agent behavior changes | Foreign roots appear in desired config but not workload SDS, or disappear after upgrade. | C09, effective SDS proof, full upgrade matrix, stop on feature change. | Mesh Platform |
| Root import broadens authentication | More B01 identities can complete mTLS to B02 workloads. | B02 `STRICT` + default-deny everywhere exported; exact principal only; sibling and wildcard tests. | B02 Service Owner |
| Trust mistaken for authorization | Bundle reconciliation is shown as successful access. | Separate desired/reconciled/effective trust and policy states; trust-only `403` is mandatory. | Security Architecture + Portal |
| Gateway terminates TLS after config drift | B02 sees a gateway identity instead of the B01 workload. | C10/R13 on every run and upgrade; reject any downstream TLS context. | Mesh Platform |
| Service-import drift or local endpoint collision | Test returns `200` without crossing the business boundary. | B02-only hostname, exact B02 SAN, serving-cluster marker, explicit endpoints. | Release/QA |
| xDS convergence causes stale authorization | A revoked caller receives a transient or persistent `200`. | Poll effective listener to a bounded deadline, record stale window, require final `403`; emergency bundle removal path. | Mesh Platform + B02 Service Owner |
| Cross-domain remote credentials leak | A mesh control plane gains administrative discovery into the other domain. | C07/R06 and secret-label inventory; explicit import/export only. | Security + GitOps Platform |
| Private CA material reaches `mgmt`, Git, logs, or evidence | Domain-wide key compromise. | Offline roots, per-cluster issuer secrets, C06/R02, evidence redaction, scoped cleanup. | PKI/Security |
| Portal outruns platform truth | UI approves a state that is not effective or bypasses destination ownership. | WP7 dependency, owner checks, read-only evidence adapter, feature rollback. | Portal + Product |
| Reverse access appears accidentally | Bilateral trust becomes bilateral authorization. | C12/R15, directional data model, separate B01-owned reverse grant. | B01 and B02 Service Owners |
| Five-cluster resource pressure | Timing failures are misread as architecture failure or success. | Preflight capacity floor, bounded readiness, resource telemetry, clean rerun on infrastructure fault. | Platform + Release/QA |
| Retired-demo state contaminates target proof | Legacy health or unrelated resources are mistaken for target acceptance. | Target-only lifecycle, exact target ownership, pre/post non-target inventory equality, and no legacy runtime probes. | Release/QA + Architecture |

## 15. Ownership and approval boundaries

- **Architecture/Product** owns this specification, scope changes, and final
  promotion.
- **Mesh Platform** owns Kind topology, Istio configuration, in-domain discovery,
  Gateways, explicit service import/export mechanics, xDS convergence, and
  upgrades.
- **PKI/Security** owns roots, intermediate lifecycle, public bundle binding,
  emergency trust removal, key custody, and security acceptance.
- **B01 service owners** own caller identity and the request for B01-to-B02
  access. They do not approve B02 policy.
- **B02 service owners** own exports, default-deny, exact foreign-principal
  grants, authorization revocation, and destination evidence.
- **GitOps Platform** owns management credentials, runtime Git, Argo CD
  reconciliation, and the separation between management and mesh discovery.
- **Portal** owns the post-proof workflow and honest state presentation; it owns
  no trust key or authorization decision.
- **Release/QA** owns clean-room runtime proof, evidence validation, upgrade and
  rollback rehearsal, and the final acceptance record.

No single approval combines trust exchange, B02 workload authorization, and
release promotion.

## 16. Definition of done

Mesh Loop implements this specification only when:

1. all locked invariants and CI gates pass;
2. R01 through R16 pass in one clean evidence-bearing five-cluster run;
3. root/intermediate rotation, emergency revocation, upgrade, and rollback are
   live-proven;
4. `mgmt` is proven control-only and free of workload issuer private material;
5. B02 observes and authorizes the exact original B01 workload principal through
   non-terminating B02 Gateways in both B02 clusters;
6. wrong identity, revoke, and reverse-direction cases fail as specified;
7. the portal, if enabled, follows the accepted platform proof and preserves
   destination ownership plus desired/reconciled/effective state separation;
8. the evidence summary is complete, sanitized, validator-approved, and signed
   off by the accountable owners; and
9. the five-cluster target can be recreated from its pinned source in a
   target-only clean room with zero missing or unknown required evidence.

The retired three-cluster ambient demo is historical evidence only. Its runtime
health and restorability are intentionally excluded from this definition of
done.

Until then, report the five-cluster architecture as **target implementation in
progress**. Report Spike 4 only as **proof of feasibility in its tested
disposable fixture**.
