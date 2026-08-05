# P5 exact authorization and revocation — PLATFORM-PROVEN

- Run ID: `20260803T170035-p5-platform-proven`
- Date/time zone: 2026-08-03, America/Chicago
- Baseline Git SHA: `2228362abe9a8c14995b299fffe6e5f58bae6c56`
- Accepted P4 commit: `39a6a0845d16d84bc1237571792922647115404f`
- P5 source commit before this evidence summary: `5e8b02f54f1e6d7616f845c9483db33fe2aa8c52`
- Retained state: P5 fixtures retained, exact grant revoked, both B02 destinations default-deny
- Final runtime Git revision: `7918a89c09bfc8eadfa83d06bb59c9343f6cab70`

## Management desired and reconciled state

P5 first closed the management-plane evidence gap disclosed in P2 through P4.
The target `mgmt` cluster now hosts a target-only Gitea runtime repository and
Argo CD `v3.3.7`. It remains free of Istio, applications, workload issuer
material, and `istio/multiCluster=true` Secrets, and it is not attached to either
P3 application-transit edge network.

Runtime Git contains the Kubernetes intent used by the final matrix: the P3
imports/exports and edge Services, the live P4 mesh ConfigMaps with only public
foreign roots, both default denies, and P5 fixtures/grant state. Kind lifecycle,
offline private roots, cluster issuer Secrets, and Docker networks remain
bootstrap-owned.

Argo uses one runtime-only service-account token per workload cluster. Each
credential is stored only as an Argo cluster Secret on `mgmt`, is constrained to
the exact managed namespaces, and has cluster-resource caching disabled. Roles
grant read access only to the ten non-secret declarative kinds Argo caches and
write access only where the per-cluster manifests require it. The acceptance
matrix proved that the account cannot read or create Secrets, create a
ClusterRoleBinding, update Nodes, create Namespaces, or create B02-owned
authorization from B01. No account has `cluster-admin`, wildcard verbs/resources,
or an Istio remote-secret label.

At final G4 all four Applications reported the same state:

| Application | Reconciled revision | Sync | Health |
| --- | --- | --- | --- |
| `federation-b01-a` | `7918a89c09bfc8eadfa83d06bb59c9343f6cab70` | `Synced` | `Healthy` |
| `federation-b01-b` | `7918a89c09bfc8eadfa83d06bb59c9343f6cab70` | `Synced` | `Healthy` |
| `federation-b02-a` | `7918a89c09bfc8eadfa83d06bb59c9343f6cab70` | `Synced` | `Healthy` |
| `federation-b02-b` | `7918a89c09bfc8eadfa83d06bb59c9343f6cab70` | `Synced` | `Healthy` |

## Exact identities and destination scope

The accepted identity contract is:

| Role | Exact workload identity |
| --- | --- |
| Allowed caller | `spiffe://b01.mesh.local/ns/checkout/sa/checkout` |
| Sibling denial control | `spiffe://b01.mesh.local/ns/checkout/sa/checkout-sibling` |
| Wrong namespace/SA control | `spiffe://b01.mesh.local/ns/checkout-wrong/sa/checkout-wrong` |
| Selected destination | `spiffe://b02.mesh.local/ns/pricing/sa/pricing` |
| Other B02 destination | `spiffe://b02.mesh.local/ns/pricing-negative/sa/pricing-negative` |

Both B01 clusters issued the same allowed caller identity. The test streamed
representative public leaf chains from every caller and destination proxy and
verified those exact URI SANs. Every participating caller, destination,
pricing client, and B02 gateway held exactly the accepted B01/B02 public-root
fingerprint pair from P4.

The B02 grant remained a separate `AuthorizationPolicy` selecting only
`app=pricing`, with one rule and one Istio principal value:
`b01.mesh.local/ns/checkout/sa/checkout`. Istio compiles that canonical field
representation to the exact Envoy RBAC matcher
`spiffe://b01.mesh.local/ns/checkout/sa/checkout`. The selected pricing workload
kept its original empty-`ALLOW` default deny. The distinct `pricing-negative`
workload had its own empty-`ALLOW` default deny and no grant.

## Forward-only grant and revoke history

| State | Runtime Git revision | Reconcile interval | Accepted effect |
| --- | --- | ---: | --- |
| P4 adoption | `8d0985cf4de02330d9579955ed46fdc5f41ed424` | n/a | all P3/P4 intent adopted by four Argo Applications |
| G0 fixtures/no grant | `6dc77cba1cfcd8148c632f1a72617d23d7e77d5a` | 10s | canonical and all controls `403` |
| rejected G1 candidate | `cc26ef5abb7abbb799b09c5e114081a54a38d16a` | 4s | blocked: compiled `spiffe://spiffe://...` matcher; live call stayed `403` |
| accepted G1 grant | `ff3ddac4ae1b029508cf4afad20aa5ae5503685a` | 4s | four canonical `200`; all negative controls `403` |
| G2 revoke | `ae82876ea2cf47838cc8092fbbfbc4cf2e4a93f6` | 4s | principal absent from both listeners; four canonical `403` |
| G3 identical regrant | `abdbad8e87483c4623d305a0be96d809ff87cb3a` | 4s | complete G1 behavior reproduced |
| G4 final revoke | `7918a89c09bfc8eadfa83d06bb59c9343f6cab70` | 5s | secure default deny retained |

The accepted G1 and G3 grant manifests had identical SHA-256 content hash
`32ef5d31084f8c77bbd724e50aec09c76bee3ef61828bf99f8210d96876236b9`.
Every transition was a new forward commit; no reset, force-push, manual policy
patch, or out-of-band delete occurred.

The rejected candidate is retained as negative evidence. Supplying the URI
scheme inside Istio `source.principals` made Istio prepend a second scheme and
compile an impossible matcher. The gate observed the exact authenticated peer
but correctly blocked the resulting `403`. The corrected representation was
committed in source Git and advanced through runtime Git without rewriting
history.

## Live authorization matrix

For G1 and the identical G3 regrant, the gate ran both B01 sources against both
B02 pricing destinations:

| Caller class | Rows | Expected and observed |
| --- | ---: | --- |
| Exact checkout caller | 4 | `200`, exact `b02-a`/`b02-b` application marker |
| Sibling service account | 4 | B02 pricing-sidecar RBAC `403` |
| Wrong namespace and service account | 4 | B02 pricing-sidecar RBAC `403` |
| Exact caller to other B02 destination | 4 | B02 negative-destination-sidecar RBAC `403` |

For G0, G2, and final G4, the four canonical pricing rows returned B02
pricing-sidecar `403` in addition to the negative controls. The final G4 state
has exactly two B02 policies per cluster: the pricing default deny and the
pricing-negative default deny. No exact allow remains.

Every forward probe used the explicit import VIP, exact encoded SNI, pinned
destination SAN, a fresh connection, and a unique probe ID. The correct B02
gateway's exact destination byte counter increased. Both B02 gateways retained
`tls_inspector` plus `tcp_proxy`, contained both destination SNI chains, and had
no HTTP manager or downstream TLS context.

For every success and denial, the destination sidecar log contained the same
probe ID and the original caller URI; no gateway identity or translated
identity appeared. Successful calls changed only the selected application's
request log and returned its exact B02 cluster/service marker. Denied calls
left destination application logs, Pod UIDs, and application restart counts
unchanged. Four B02-to-B01 probes remained unroutable or denied and never
reached a B01 application.

The state reconciler recorded adjacent start/finish epochs and authoritative
four- or five-second G2/G4 convergence intervals. A later G4 assertion display
used the stored start epoch after the execution environment clock advanced and
therefore printed an inflated elapsed value; the listener was already absent on
its first assertion poll. The reconciler interval, exact Argo revision, and
effective listener absence are the accepted timing evidence.

## Rollback and retained boundary

The scoped P5 package rollback is:

```sh
infra/bootstrap/federation/57-p5-gitops-state.sh rollback ROLLBACK
make federation-acceptance-p4
```

It first requires/retains absence of the exact grant, creates a forward runtime
Git commit that removes only P5 callers, copied wrong-namespace routes, the
second destination, and its deny, and lets Argo prune those objects. P3 imports,
exports, edge Services/networks, P4 root bindings, and the pricing default deny
remain. Full target cleanup/reset and clean-room reproduction are deferred to
P7, where inventory parity is a blocking live gate.

## Boundary decision

P5 is **accepted** and the target is **PLATFORM-PROVEN**. P6 may now add the
narrow portal federation workflow. The portal must write the same runtime Git
model, preserve B02 ownership, keep desired/reconciled/effective state distinct,
and drive the exact `503 -> 403 -> 200 -> sibling 403 -> revoke 403` sequence. It
may not handle CA private material, apply resources directly, create reverse
access, translate identity, or treat Argo `Synced` as effective proof.
