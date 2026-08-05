# P3 explicit B02 export / B01 import with local-root TLS failure

- Run ID: `20260803T152240-p3-local-root-route`
- Date/time zone: 2026-08-03, America/Chicago
- Baseline Git SHA: `2228362abe9a8c14995b299fffe6e5f58bae6c56`
- Accepted P2 commit: `2d0726230e9680927d4f8ea12d8bccb7c2fdabb0`
- P3 candidate commit: `c199473`
- Retained state: P3 route applied, public roots still local-only, no authorization
- Gates: `make federation-acceptance-p3` passed before rollback and after identical reapply

## Exact export/import contract

B02 owns two explicit exports and separate edge gateway Services. Both B01
clusters own the matching imports. There is no B02 Kubernetes API discovery
credential in B01.

| Destination owner | Export/import host | Import VIP | Encoded SNI | Server SAN | Edge gateway |
| --- | --- | --- | --- | --- | --- |
| `b02-a` | `pricing-b02-a.pricing.svc.cluster.local` | `240.20.0.1` | `outbound_.80_._.pricing-b02-a.pricing.svc.cluster.local` | `spiffe://b02.mesh.local/ns/pricing/sa/pricing` | `10.216.255.200:15443` |
| `b02-b` | `pricing-b02-b.pricing.svc.cluster.local` | `240.20.0.2` | `outbound_.80_._.pricing-b02-b.pricing.svc.cluster.local` | `spiffe://b02.mesh.local/ns/pricing/sa/pricing` | `10.217.255.200:15443` |

The effective B01 clusters use an upstream TLS transport socket with workload
SDS secret `default`, validation SDS secret `ROOTCA`, and the exact SAN above.
Effective EDS contained exactly one endpoint for each host: its declared edge
gateway on `15443`. No B01-local, workload-Pod, management, or undeclared
gateway endpoint appeared.

Retained B02 edge Service UIDs:

- `b02-a/istio-federation-gateway-b02-a`:
  `7172ab49-6182-49b7-b45d-435f4fe5bd73`
- `b02-b/istio-federation-gateway-b02-b`:
  `21d568d9-5dcc-47d8-a36a-a75483839f67`

## Directional edge networks

P3 does not attach B01 nodes to B02's internal cluster networks. It creates two
explicit transit-only networks, all attachments at gateway priority `-1`:

| Edge network | Subnet | Exact attached nodes |
| --- | --- | --- |
| `mesh-loop-federation-edge-b02-a` | `10.216.0.0/16` | `b01-a`, `b01-b`, `b02-a` |
| `mesh-loop-federation-edge-b02-b` | `10.217.0.0/16` | `b01-a`, `b01-b`, `b02-b` |

B02 nodes have no B01 internal-network attachment, B01 nodes have no B02
internal-network attachment, and `mgmt` has no edge attachment.

## Effective local-root SDS state

The gate stream-filtered only public `ROOTCA` material; it never persisted a
complete proxy-secret dump. Every relevant proxy had exactly one certificate:

| Proxies | Root count | SHA-256 fingerprint |
| --- | ---: | --- |
| `b01-a` checkout client, `b01-b` checkout client | 1 each | `EB:28:3B:29:1D:E3:F9:ED:09:D8:42:DD:6A:ED:91:74:4A:F7:84:AE:C8:43:C5:C5:B1:53:57:47:3D:0D:9D:60` |
| `b02-a`/`b02-b` pricing workloads | 1 each | `30:92:E1:07:0F:DE:03:0C:EA:27:C7:F0:C5:EA:0E:F8:97:55:D5:F9:BE:4B:78:4E:E3:89:09:9B:AC:5F:B2:72` |
| `b02-a`/`b02-b` east-west gateways | 1 each | `30:92:E1:07:0F:DE:03:0C:EA:27:C7:F0:C5:EA:0E:F8:97:55:D5:F9:BE:4B:78:4E:E3:89:09:9B:AC:5F:B2:72` |

Effective mesh config contained no `caCertificates` and no
`trustDomainAliases`. No B02 proxy contained the B01 root and no B01 proxy
contained the B02 root.

## Gateway pass-through proof

Each B02 `0.0.0.0:15443` listener had:

- `envoy.filters.listener.tls_inspector`;
- exactly one filter chain matching its export's encoded SNI;
- `envoy.filters.network.tcp_proxy` targeting the identically named
  `outbound_.80_._.<host>` cluster; and
- no HTTP connection manager, `DownstreamTlsContext`, downstream certificate
  SDS reference, validation SDS reference, or static listener certificate/key.

The gateway never terminated the workload TLS connection or substituted a
gateway identity.

## Four-call negative matrix

The gate ran the following matrix twice, once before rollback and again after
identical reapply:

| Source | Imported destination | Result | Source evidence | B02 evidence |
| --- | --- | ---: | --- | --- |
| `b01-a` | `pricing-b02-a...` | `503` | exact edge A upstream; certificate verification failure | edge A gateway forwarded to the `b02-a` pricing Pod; app unchanged |
| `b01-a` | `pricing-b02-b...` | `503` | exact edge B upstream; certificate verification failure | edge B gateway forwarded to the `b02-b` pricing Pod; app unchanged |
| `b01-b` | `pricing-b02-a...` | `503` | exact edge A upstream; certificate verification failure | edge A gateway forwarded to the `b02-a` pricing Pod; app unchanged |
| `b01-b` | `pricing-b02-b...` | `503` | exact edge B upstream; certificate verification failure | edge B gateway forwarded to the `b02-b` pricing Pod; app unchanged |

Every call used a unique probe ID and a fresh connection. DNS failure, no-route,
connection refusal, timeout, empty EDS, ambiguous `503`, `403`, and application
responses are hard failures. For every call the corresponding B02 application
log was byte-identical and its Pod UID/application restart count was unchanged.
Gateway-to-destination access evidence prevents unchanged app logs from passing
when traffic never reaches B02.

## Rollback and reapply

`make federation-p3-rollback` deleted only:

- the two B01 ServiceEntry/DestinationRule import sets;
- the two B02 export ConfigMaps, MetalLB edge pools/advertisements, and edge
  gateway Services; and
- the two P3 edge networks and their validated attachments.

It retained all five clusters, the four workloads and clients, PKI, same-domain
gateways, HA policies, and the exact four-secret P2 discovery graph. The full
`make federation-acceptance-p2` gate then passed again, including both roots and
four leaf SANs, the eight directed identity calls, 5/5 B01 and B02 full-node
failover probes, and exact-route recovery. The same P3 candidate was reapplied
and the complete four-call P3 gate passed again.

The first immediate reapply after full-node recovery failed closed on a
transient Docker/Kind ownership-read race; seconds later every immutable marker
was present. The lifecycle preflight now polls the unchanged exact conformance
predicate for at most 30 seconds. It does not repair or rewrite a nonconforming
target.

## Boundary decision

P3 is **accepted**. P4 may exchange only the two public roots, each bound to the
exact foreign trust domain, while retaining this route and zero authorization.
No P4 bundle, B02 `AuthorizationPolicy`, reverse export/import, cross-domain API
credential, alias, private key, portal state, or identity translation exists at
this checkpoint.
