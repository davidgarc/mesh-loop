# Five-cluster local-demo completion

- Owner scope: disposable laptop demo, not production
- Decision: `COMPLETE` for the local-demo scope
- Live proof source: `4413a1a49599a8029de57992e3870661bc5dfd40`
- Retained terminal runtime revision: `c1be2064c594bfffcb02cdc3822e4455337c8769`
- Terminal authorization: revoked

The retained target and accepted evidence satisfy the owner-defined completion
bar:

| Required local-demo gate | Accepted evidence |
| --- | --- |
| Five all-sidecar clusters | [P1 topology](../20260803T131005-p1-topology/summary.md) |
| Distinct B01/B02 roots and trust domains; same-domain connectivity | [P2 identity and in-domain proof](../20260803T143933-p2-in-domain/summary.md) |
| B01-to-B02 L4 pass-through preserves the original SPIFFE identity | [P4 bound-root proof](../20260803T155705-p4-bound-public-roots/summary.md) |
| Local-roots TLS failure | [P3 route proof](../20260803T152240-p3-local-root-route/summary.md) |
| Bundle/no policy `403`; exact principal `200`; sibling `403`; revoke `403` | [P5 platform proof](../20260803T170035-p5-platform-proven/summary.md) and [P6 guided proof](../20260804T085601-p6-portal-guided/summary.md) |
| Deterministic local lifecycle and concise operator flow | `make federation-down`, `make federation-demo-up`, `make federation-demo-reset`, and [demo script](../../../federation-demo-script.md) |

The final live run also reproduced the complete P0-P6 sequence and left all
four Argo Applications `Synced`/`Healthy` at the terminal revoked revision.
Its separate production-style validator did not complete because its manifest
recorded a stale bootstrap revision. Under the corrected owner scope, that P7
validator and another clean-room rebuild are intentionally not completion
gates. Existing P7 canary, resilience, rotation, and validator work is preserved
as optional engineering history.

The legacy three-cluster ambient demo remains retired and out of scope.
