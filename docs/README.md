# Mesh Loop documentation

## Canonical target

- [Mesh Loop canonical implementation specification](mesh-loop-implementation-spec.md)
  is the controlling architecture, implementation sequence, acceptance contract,
  and ownership model for the five-cluster sidecar target.

The isolated target is complete as a disposable local laptop demo. Its required
five-cluster identity/trust/authorization matrix is live-proven through P6.
P7 canary, HA/resilience, rotation, and clean-room artifacts are retained for
engineering reference but are not completion or release gates for this scope.
Spike 4 remains feasibility provenance rather than target acceptance.

- [Five-cluster local demo script](federation-demo-script.md) gives the reset,
  proof, and teardown commands.

## Retired legacy demo

- [Architecture](architecture.md) documents the historical three-cluster
  ambient demo.
- [Demo script](demo-script.md) is the historical presenter flow.
- [Runbook](runbook.md) retains historical operation and troubleshooting notes.

The three-cluster ambient demo is retired historical material. Its ability to
start, report status, or pass smoke tests is not a release blocker, rollback
requirement, or completion gate for the five-cluster sidecar target. Legacy
runtime artifacts remain outside federation lifecycle commands until a separate,
explicitly approved retirement cleanup.

- [Decision 0008](decisions/0008-retire-ambient-release-gate.md) records the
  target-only release boundary and the legacy cleanup constraint.

## Federation evidence

- [Local-demo completion decision](evidence/federation/20260804-local-demo-complete/summary.md)
  maps the owner-approved completion bar to the accepted P1-P6 evidence and
  retained live target.
- [Target-only terminal-revision validator failure](evidence/federation/20260804T205725Z-p7-target-clean-room-validator-failed/summary.md)
  records a passed lifecycle whose separate validator rejected the stale
  bootstrap Git revision in its manifest. It is not an acceptance result.
- [Target-only P5 source-freeze failure](evidence/federation/20260804T203422Z-p7-target-clean-room-failed/summary.md)
  records the stale P0-P4 freeze anchor and the exact seven-file P7 hardening
  boundary. It is not an acceptance result.
- [Target-only runtime Git publication failure](evidence/federation/20260804T213000Z-p7-target-clean-room-failed/summary.md)
  records the fail-closed empty remote repository and the strengthened exact-ref
  publication gate. It is not an acceptance result.
- [Target-only post-restart generation failure](evidence/federation/20260804T210000Z-p7-target-clean-room-failed/summary.md)
  records the stale pod-generation race and the strengthened stable-generation
  webhook gate. It is not an acceptance result.
- [Target-only clean-room failed run](evidence/federation/20260804T200000Z-p7-target-clean-room-failed/summary.md)
  records the fail-closed MetalLB webhook readiness race after P2 restart and
  the required bounded recovery gate. It is not an acceptance result.
- [Retired ambient baseline interruption](evidence/federation/20260804T193000Z-p7-clean-room-retired-baseline/summary.md)
  records the owner-directed stop of the obsolete rollback rehearsal and the
  target-only continuation boundary. It is not an acceptance result.
- [P7 resilience and upgrade preflight](evidence/federation/20260804T173706Z-p7-upgrade-preflight/summary.md)
  records the accepted rotation, emergency recovery, restart rehearsal, and
  read-only upgrade preflight.
- [P7 mixed-version upgrade canary](evidence/federation/20260804T183000Z-p7-upgrade-canary/summary.md)
  records the safe first-attempt diagnosis, fail-closed correction, accepted
  serial canaries, exact peer identities, and final `1.30.3` restoration. It is
  preserved optional engineering evidence, not a local-demo gate.

## Decision records and history

Decision records live under [`decisions/`](decisions/). Build history lives
under [`build-log/`](build-log/). Older reports and spikes are evidence inputs;
when they conflict with the canonical target, the implementation specification
controls.
