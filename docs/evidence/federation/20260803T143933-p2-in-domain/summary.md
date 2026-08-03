# P2 independent PKI and in-domain sidecar multicluster acceptance

- Run ID: `20260803T143933-p2-in-domain`
- Date/time zone: 2026-08-03, America/Chicago
- Baseline Git SHA: `2228362abe9a8c14995b299fffe6e5f58bae6c56`
- P1 evidence commit: `bb2ef77`
- P2 candidate parent: `f3ea0eb858d1d4a2f88def2159be466afee07bff`
- Combined gate: `make federation-acceptance-p2` passed
- Runtime disposition: retained for P3; the P1 exact-target cleanup remains the reset path

## Selected runtime

All five clusters run Kubernetes `v1.35.0` on the digest-pinned Kind node.
The four workload clusters run Istio `1.30.3` in sidecar mode with
`ISTIO_MULTIROOT_MESH=true` on Istiod and `PROXY_CONFIG_XDS_AGENT=true` in
effective proxy bootstrap metadata. `mgmt` remains control-only: no Istio
namespace, mesh pod, application pod, remote secret, or CA key is present.

| Cluster | Cluster UID | Mesh ID | Trust domain | Advertised node IP |
| --- | --- | --- | --- | --- |
| `mgmt` | `7b3a3197-758f-46d6-946f-48f45532e3a8` | none | none | `10.211.0.2` |
| `b01-a` | `1aafc240-d086-42f9-88ce-b816594728cc` | `b01-mesh` | `b01.mesh.local` | `10.212.0.2` |
| `b01-b` | `c5e75fec-8a8d-4f7b-a552-942ca1b0f5f2` | `b01-mesh` | `b01.mesh.local` | `10.213.0.2` |
| `b02-a` | `9bb44729-355e-4a11-a47e-246911a3240a` | `b02-mesh` | `b02.mesh.local` | `10.214.0.2` |
| `b02-b` | `229a7b2c-0c51-430e-b525-cfdd931e2e1b` | `b02-mesh` | `b02.mesh.local` | `10.215.0.2` |

Each workload node has its own dedicated network at gateway priority `0` and
only its same-domain peer network at priority `-1`. Repeated full-container
restarts proved that the dedicated node IP remains stable. No node is attached
to a foreign business-domain network.

## PKI boundaries and custody

The untracked, mode-`0700` runtime PKI directory contains two offline roots and
four cluster-specific issuers. The combined acceptance gate verified every
intermediate positively against its own root, negatively against the foreign
root, and verified four live leaf certificates and exact URI SANs.

| Domain | Root SHA-256 fingerprint | Root public-key SHA-256 |
| --- | --- | --- |
| B01 | `EB:28:3B:29:1D:E3:F9:ED:09:D8:42:DD:6A:ED:91:74:4A:F7:84:AE:C8:43:C5:C5:B1:53:57:47:3D:0D:9D:60` | `6c98ef33ae030915710d2c839607a5af85c287b407b66c4f1f529959cd91bdb6` |
| B02 | `30:92:E1:07:0F:DE:03:0C:EA:27:C7:F0:C5:EA:0E:F8:97:55:D5:F9:BE:4B:78:4E:E3:89:09:9B:AC:5F:B2:72` | `b175a533a2c14e2746eced4d21c17ad80556130de48fad2cd7ec6a6612c4df60` |

Leaf URI SAN evidence:

- `b01-a`, `b01-b`: `spiffe://b01.mesh.local/ns/checkout/sa/checkout`
- `b02-a`, `b02-b`: `spiffe://b02.mesh.local/ns/pricing/sa/pricing`

Only each cluster's issuer material is installed as its local `cacerts` secret.
Git, `mgmt`, and this evidence bundle contain no private-root key, intermediate
key, bearer token, or kubeconfig client key.

## Exact discovery graph

Only same-domain remote credentials exist:

| Holder | Sole remote secret |
| --- | --- |
| `b01-a` | `istio-remote-secret-b01-b` |
| `b01-b` | `istio-remote-secret-b01-a` |
| `b02-a` | `istio-remote-secret-b02-b` |
| `b02-b` | `istio-remote-secret-b02-a` |

`mgmt` has none. Effective mesh config has no foreign `caCertificates`, no
`trustDomainAliases`, and no P3 `ServiceEntry` or `AuthorizationPolicy`.
P2 reconciliation is direct and deterministic; continuous Argo CD ownership is
deliberately deferred to the platform work package rather than claimed here.

## Directed identity and marker matrix

The final combined gate made all eight exact-endpoint requests and matched a
unique destination marker plus a probe-bound destination-sidecar access log:

| Source | Destination | Marker | Destination-observed peer |
| --- | --- | --- | --- |
| `b01-a` | `b01-a` | `b01-a` | `spiffe://b01.mesh.local/ns/checkout/sa/checkout` |
| `b01-a` | `b01-b` | `b01-b` | `spiffe://b01.mesh.local/ns/checkout/sa/checkout` |
| `b01-b` | `b01-b` | `b01-b` | `spiffe://b01.mesh.local/ns/checkout/sa/checkout` |
| `b01-b` | `b01-a` | `b01-a` | `spiffe://b01.mesh.local/ns/checkout/sa/checkout` |
| `b02-a` | `b02-a` | `b02-a` | `spiffe://b02.mesh.local/ns/pricing/sa/pricing` |
| `b02-a` | `b02-b` | `b02-b` | `spiffe://b02.mesh.local/ns/pricing/sa/pricing` |
| `b02-b` | `b02-b` | `b02-b` | `spiffe://b02.mesh.local/ns/pricing/sa/pricing` |
| `b02-b` | `b02-a` | `b02-a` | `spiffe://b02.mesh.local/ns/pricing/sa/pricing` |

Kubernetes 1.35 represents the Istio proxy as a restartable native init
container. The gate inspects both regular and init container sets and proved a
live proxy on every application and client pod; no ambient enrollment,
ztunnel, or waypoint exists.

## Full-node loss, HA policy, and recovery

Stopping `b01-a-control-plane` and `b02-a-control-plane` showed that Istio
retains the unavailable remote gateway as a stale EDS host. That behavior is
reported rather than hidden. A domain-local aggregate-service policy applies a
one-second connect timeout, consecutive-error ejection, and three bounded
retries; exact-cluster probe services are untouched.

For each domain, after the node was fully stopped:

- EDS still reported two hosts;
- five of five fresh `Connection: close` requests succeeded;
- every response carried the surviving `-b` cluster marker; and
- no response crossed the B01/B02 boundary.

After each restart, the gate tolerated bounded API bootstrap transients, then
required the exact remote service route—not merely Node/Pod Ready—to succeed
again with the recovered cluster marker and expected SPIFFE identity.

P2 is **accepted**. P3 may add only the narrow, public-root-bound B01-to-B02
trust import, explicit exported service route, and exact-principal destination
authorization described by the canonical specification.
