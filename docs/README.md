# Mesh Loop documentation

## Canonical target

- [Mesh Loop canonical implementation specification](mesh-loop-implementation-spec.md)
  is the controlling architecture, implementation sequence, acceptance contract,
  and ownership model for the five-cluster sidecar target.

The target is not the current runtime. Spike 4 is feasibility evidence, not a
five-cluster product implementation.

## Current rollback baseline

- [Architecture](architecture.md) documents the current three-cluster ambient
  demo.
- [Demo script](demo-script.md) is the presenter flow for that baseline.
- [Runbook](runbook.md) covers baseline operation and troubleshooting.

The ambient demo remains the immutable rollback baseline; it is not an
intermediate version of the five-cluster sidecar target.

## Decision records and history

Decision records live under [`decisions/`](decisions/). Build history lives
under [`build-log/`](build-log/). Older reports and spikes are evidence inputs;
when they conflict with the canonical target, the implementation specification
controls.
