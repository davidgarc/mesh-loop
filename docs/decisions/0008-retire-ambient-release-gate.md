# 0008: Retire the ambient demo as a release gate

- Status: Accepted
- Date: 2026-08-04

## Decision

The historical three-cluster `mgmt`/`east`/`west` ambient demo is retired. Its
ability to start, report status, pass smoke tests, or be restored is not a
rollback requirement, release blocker, or definition-of-done criterion for the
five-cluster all-sidecar target.

P7 release acceptance is target-only. It requires an exact target nuke,
clean-room P0-P6 reproduction from an immutable source revision, a retained
secure-revoked terminal state, sanitized evidence, and a live zero-unknown
validator result. Pre-existing non-target cluster and Docker-network inventory
must remain unchanged across that lifecycle.

## Runtime boundary

Federation commands may tolerate retained legacy `east` and `west` clusters but
must not inspect them as acceptance evidence or mutate them. A non-target
`mgmt` is an unavoidable name collision with the canonical target and remains a
fail-closed preflight condition.

If an interrupted obsolete rollback rehearsal created a non-target `mgmt`, its
cluster and `mesh-mgmt` network may be removed only as cleanup of that run-owned
rehearsal. This exception does not authorize removal of retained `east`, `west`,
`mesh-east`, or `mesh-west` artifacts. Their retirement requires a separate,
explicitly approved and documented operation after the target is proven.

## Consequences

- Ambient `make up`, `make demo`, `make status`, and `make smoke` are absent
  from the P7 lifecycle and validator contract.
- Historical ambient evidence remains in Git but does not establish current
  product acceptance.
- Target recovery restores a prior accepted target revision or recreates only
  the five-cluster profile; it never converts sidecars to ambient.
- The five-cluster target's own clean-room acceptance is the final technical
  completion criterion before accountable-owner sign-off.
