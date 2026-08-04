# Five-cluster local federation demo

This is a disposable, owner-operated laptop demo. It is not a production
service-mesh deployment.

## Prepare

```sh
make federation-demo-reset
make federation-status
```

The reset is destructive only to `mgmt`, `b01-a`, `b01-b`, `b02-a`, `b02-b`,
their seven dedicated federation networks, and `.demo/federation`. Retired
`east`/`west` clusters and unrelated Docker state remain out of scope.

The ready state has five sidecar clusters, separate B01/B02 roots and trust
domains, same-domain multicluster connectivity, the directional B01-to-B02
pass-through route, bound public roots, no exact allow, and the portal on
control-only `mgmt`.

## Run the proof

```sh
make federation-acceptance-p6
```

Point out these outcomes in order:

1. Local roots only: all four B01-to-B02 calls fail TLS as `503`; B02 apps are
   untouched.
2. Foreign roots bound, no exact allow: B02 sidecars see the original
   `spiffe://b01.mesh.local/ns/checkout/sa/checkout` identity and return `403`.
3. Exact B02-owned allow: both B01 sources reach both B02 destinations with
   `200` through `AUTO_PASSTHROUGH :15443`.
4. Sibling and wrong-namespace identities remain `403`.
5. Revoke the exact allow: the original caller returns to `403`.

The command leaves the demo in the secure revoked state. Same-domain B01 and
B02 connectivity, distinct root fingerprints, and exact leaf URI SANs are
retained in the [P2 evidence](evidence/federation/20260803T143933-p2-in-domain/summary.md).

## Stop or rebuild

```sh
make federation-down       # remove only the five-cluster target
make federation-demo-up    # build from a clean target boundary
make federation-demo-reset # exact target reset plus demo-up
```

The retired ambient demo is historical only and is never a prerequisite,
rollback target, or completion gate.
