# P4 bound public roots with B02 default deny

- Run ID: `20260803T155705-p4-bound-public-roots`
- Date/time zone: 2026-08-03, America/Chicago
- Baseline Git SHA: `2228362abe9a8c14995b299fffe6e5f58bae6c56`
- Accepted P3 commit: `247de77`
- P4 candidate commit: `a441027`
- Retained state: P4 bilateral public-root bindings and B02 empty default-deny applied
- Gates: `make federation-acceptance-p4` passed after a complete P4 rollback, P3 acceptance, and identical P4 reapply

## Desired and reconciled state

The Git contract contains two metadata-only public-bundle declarations:

| Owning domain | Exact foreign trust-domain binding | Runtime source |
| --- | --- | --- |
| B01 | `b02.mesh.local` | B02 public self-signed root certificate |
| B02 | `b01.mesh.local` | B01 public self-signed root certificate |

No PEM, private key, issuer credential, Kubernetes API credential, trust-domain
alias, reverse route, or authorization grant is stored in the P4 contract. The
runtime reconciler validated that each source was a public self-signed CA, that
the two roots and public keys were distinct, and rendered only public PEM into
the ignored mode-`0700` runtime directory.

The retained public-root fingerprints are:

- B01: `EB:28:3B:29:1D:E3:F9:ED:09:D8:42:DD:6A:ED:91:74:4A:F7:84:AE:C8:43:C5:C5:B1:53:57:47:3D:0D:9D:60`
- B02: `30:92:E1:07:0F:DE:03:0C:EA:27:C7:F0:C5:EA:0E:F8:97:55:D5:F9:BE:4B:78:4E:E3:89:09:9B:AC:5F:B2:72`

P4 uses a deterministic direct reconcile into the four workload control
planes. It does not claim an Argo CD reconciliation path; management-plane
GitOps remains a later platform phase.

## Effective trust and policy state

The live gate inspected the public `ROOTCA` secret only. Each of the six
participating proxies contained exactly the two fingerprints above, once each:

- B01 checkout clients in `b01-a` and `b01-b`;
- B02 pricing workloads in `b02-a` and `b02-b`; and
- B02 east-west gateways in `b02-a` and `b02-b`.

B01 mesh configuration bound only the B02 certificate to
`b02.mesh.local`. B02 mesh configuration bound only the B01 certificate to
`b01.mesh.local`. Neither side contained `trustDomainAliases`.

Each B02 cluster had exactly one `AuthorizationPolicy`: an empty `ALLOW`
policy selecting `app=pricing`. That is the B02-owned default deny for the
destination workload. B01 and management contained no authorization state,
and no exact principal grant existed.

The B02 inbound pricing listener authenticated both exact workload trust
domains. The retained P3 import clusters still required the exact B02 pricing
SAN, and both `15443` gateways remained TCP/SNI pass-through listeners with no
downstream TLS termination or gateway identity substitution.

## Four-call default-deny matrix

The accepted gate used unique probe IDs and fresh connections:

| Source | Imported destination | Result | Authenticated by | Application |
| --- | --- | ---: | --- | --- |
| `b01-a` checkout | `pricing-b02-a.pricing.svc.cluster.local` | `403` | B02 pricing sidecar, original B01 checkout SPIFFE ID | unchanged |
| `b01-a` checkout | `pricing-b02-b.pricing.svc.cluster.local` | `403` | B02 pricing sidecar, original B01 checkout SPIFFE ID | unchanged |
| `b01-b` checkout | `pricing-b02-a.pricing.svc.cluster.local` | `403` | B02 pricing sidecar, original B01 checkout SPIFFE ID | unchanged |
| `b01-b` checkout | `pricing-b02-b.pricing.svc.cluster.local` | `403` | B02 pricing sidecar, original B01 checkout SPIFFE ID | unchanged |

For every call, B01 source telemetry and the B02 destination-sidecar denial log
agreed on the peer:
`spiffe://b01.mesh.local/ns/checkout/sa/checkout`. The exact per-destination
gateway received-byte counter increased, proving traversal of the retained P3
gateway route. The destination application logs, Pod UIDs, and application
restart counts were unchanged.

## Rollback and identical reapply

`make federation-p4-rollback` removed foreign root bindings first and waited
until all six participating proxies exposed exactly their single local public
root and the B02 inbound foreign-principal matcher disappeared. Trust removal
does not retroactively invalidate an already-established mTLS connection, so
the rollback then asked only the two B01 checkout client sidecars to exit via
their Envoy admin endpoint. Kubelet restarted each native sidecar in the same
Pod; the gate required an increased proxy restart count, Pod readiness, and a
one-root SDS view before the B02 default-deny policy was deleted.

The retained P3 route then passed its complete live gate. All four paths
returned an exact TLS-certificate-verification `503`, both applications were
unchanged, and no foreign root, P4 policy, reverse route, or cross-domain
credential remained. The identical P4 candidate was reapplied, and the full
static/effective/four-call P4 gate returned the four exact `403` denials above.

## Boundary decision

P4 is **accepted**. Mutual workload authentication across B01 and B02 is live,
the B02 workload observes the original B01 SPIFFE principal, and B02 still
denies every request because no principal grant exists. P5 may add only the
scoped B02 authorization objects and negative callers/destination needed for
the exact allow/deny/revocation matrix. Portal, user JWT, identity translation,
trust-domain aliases, shared roots, reverse routing, and cross-domain discovery
credentials remain out of scope.
