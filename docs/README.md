# Mesh Loop documentation

## Canonical target

- [Mesh Loop canonical implementation specification](mesh-loop-implementation-spec.md)
  is the controlling architecture, implementation sequence, acceptance contract,
  and ownership model for the five-cluster sidecar target.

The isolated target is implemented and live-proven through the P7 serial
mixed-version canary, but it is not release-accepted. The clean-room lifecycle,
final evidence validation, and owner sign-off remain blocking. Spike 4 is
feasibility evidence, not product acceptance.

## Current rollback baseline

- [Architecture](architecture.md) documents the current three-cluster ambient
  demo.
- [Demo script](demo-script.md) is the presenter flow for that baseline.
- [Runbook](runbook.md) covers baseline operation and troubleshooting.

The ambient demo remains the immutable rollback baseline; it is not an
intermediate version of the five-cluster sidecar target.

## Federation evidence

- [P7 resilience and upgrade preflight](evidence/federation/20260804T173706Z-p7-upgrade-preflight/summary.md)
  records the accepted rotation, emergency recovery, restart rehearsal, and
  read-only upgrade preflight.
- [P7 mixed-version upgrade canary](evidence/federation/20260804T183000Z-p7-upgrade-canary/summary.md)
  records the safe first-attempt diagnosis, fail-closed correction, accepted
  serial canaries, exact peer identities, and final `1.30.3` restoration. It
  explicitly remains blocked on clean-room reproduction and final sign-off.

## Decision records and history

Decision records live under [`decisions/`](decisions/). Build history lives
under [`build-log/`](build-log/). Older reports and spikes are evidence inputs;
when they conflict with the canonical target, the implementation specification
controls.
