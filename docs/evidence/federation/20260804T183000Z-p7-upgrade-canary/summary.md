# P7 mixed-version upgrade canary — LIVE-PROVEN / CLEAN-ROOM PENDING

- Run ID: `20260804T183000Z-p7-upgrade-retry`
- Date/time zone: 2026-08-04, America/Chicago
- Frozen ambient rollback baseline: `2228362abe9a8c14995b299fffe6e5f58bae6c56`
- Accepted canary source: `b015ac993f76936a8664c837c079f589b79f1dad`
- Live runtime Git revision: `1868a156b219626251cffe24b80743d67f37cdfc`
- B01 rotation ID: `p7-20260804-release4`
- Adjacent/final Istio: `1.29.6` / `1.30.3`
- Terminal state: stage `restored`; exact grant revoked; no adjacent revision residue
- Release decision: **BLOCK** until the exact clean-room reproduction, final
  evidence validator, and accountable owner sign-off pass

## Failure-driven correction

The first approved attempt at source
`d7731ba5de9751354cd6bad17db4d4254cfd1521` stopped safely during the
`b01-a` matrix. Revisioned Istiod discovered the `b01-b` endpoint as
`spiffe://cluster.local/ns/checkout/sa/checkout`, which produced an exact SAN
verification failure. Automatic workload/gateway restoration succeeded, but
cleanup exposed an unsupported `helm list --all` flag; the adjacent Istiod was
then removed with the bounded restore path and the pristine matrix passed.

The accepted fix does not add trust aliases, shared roots, identity
translation, or relaxed certificate verification. A revisioned control plane
reads the same revision-named MeshConfig from each remote cluster, so the
runner temporarily stages an exact, run-owned MeshConfig copy on the pinned
peer. The matrix requires Istiod endpoint state to contain the exact
business-domain SPIFFE service account before route probes. Cleanup refuses to
delete a peer ConfigMap unless its label and run annotation match, and the Helm
query now uses the installed CLI's supported default status behavior.

The same review also found that client-side application had copied each remote
discovery Secret into `kubectl.kubernetes.io/last-applied-configuration`.
Exactly those four redundant metadata annotations were removed without
changing Secret data. Bootstrap now uses server-side apply, explicitly removes
legacy copies, and the P2/P7 live gates fail closed if the annotation exists.

Static hostile re-review returned **ACCEPT** with no actionable findings.

## Frozen preflight

The fresh preflight stage reached `prepared` at the accepted source/runtime
tuple. Both Istio directions passed `istioctl x precheck`, the two archives and
charts matched their immutable version/SHA contracts, gateway Service
identities matched the earlier baseline, all 18 expected proxies were
exclusively associated with default Istio `1.30.3`, and the complete
rotated-root/security matrix passed.

| Cluster | Service UID | ClusterIP | LoadBalancer IP |
| --- | --- | --- | --- |
| `b01-a` | `6d21e78a-ed26-43ee-b953-11477dbe7425` | `10.102.164.92` | `10.212.255.200` |
| `b02-a` | `c4375b2c-ed91-4ad8-b1a1-d05fe93d7f8d` | `10.104.244.129` | `10.214.255.200` |

## Accepted serial canary

The approval-gated runner completed every serial state and invoked the full
matrix after each transition:

1. `b01-a` on `1.29.6`, with `b01-b` pinned to `1.30.3`;
2. `b01-a` and `b02-a` on `1.29.6`, with both peers pinned to `1.30.3`;
3. `b01-a` restored to `1.30.3`, with only `b02-a` on `1.29.6`; and
4. all four workload clusters restored to default `1.30.3`.

At the mixed-version checkpoints, structured xDS association proved five
`b01-a` proxies and four `b02-a` proxies on the adjacent revision. Istiod's
structured endpoint state proved:

- `b01-a` remote `Kubernetes/b01-b` endpoint:
  `spiffe://b01.mesh.local/ns/checkout/sa/checkout`; and
- `b02-a` remote `Kubernetes/b02-b` endpoint:
  `spiffe://b02.mesh.local/ns/pricing/sa/pricing`.

Each matrix retained exact semantic MeshConfig, `ISTIO_MULTIROOT_MESH=true`,
`PROXY_CONFIG_XDS_AGENT=true`, synchronized xDS, in-domain route markers or
destination-sidecar default-deny evidence, rotated-root SDS, exact cross-domain
SNI/SAN, `AUTO_PASSTHROUGH :15443`, original workload peer, negative and
reverse denials, and the secure grant-revoked authorization state.

## Terminal proof and remaining boundary

The runner ended with:

`PASS P7 live upgrade: serial 1.29.6 canaries b01-a then b02-a, mixed-version matrices, serial forward restoration, no adjacent revision residue, and final all-1.30.3 matrix`

Both temporary peer ConfigMaps were removed. The two gateway Service UIDs,
ClusterIPs, and load-balancer IPs were unchanged. All 18 expected proxies were
back on default Istio `1.30.3`, the runtime Git revision remained frozen, and
the final full matrix passed.

No clean-room destruction occurred in this change window. Release remains
blocked until the separately bounded clean-room lifecycle reproves the ambient
baseline, reproduces P0-P6 from the accepted target source, retains the secure
grant-revoked five-cluster target, validates the final evidence set, and obtains
accountable owner sign-off.
