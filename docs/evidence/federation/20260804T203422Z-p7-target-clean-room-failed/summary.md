# P7 target-only clean-room P5 source-freeze failure

- Run ID: `20260804T203422Z-p7-target-clean-room`
- Target source: `34cd7e7b64248c565bc2cce5d80f3c5f18372b44`
- Result: `FAIL-CLOSED`
- Failed step: `p5-g0-acceptance`

The run passed exact target nuke, P0/P1, PKI, same-domain identity and
full-cluster recovery, P3 and P4 apply/rollback/reapply, exact runtime Git
publication, all-four-Application reconciliation, and management GitOps
acceptance. P5 G0 then reconciled its denied fixtures, but the P5 source gate
stopped before accepting their live behavior.

The source gate still compared every original P0-P4 file only with the
pre-P5 revision. It therefore rejected seven files intentionally changed by
already-reviewed P7 safety work: retired-demo isolation, exact target
ownership, mixed-version canary hardening, MetalLB validation recovery, and
stable pod-generation recovery. The first reported mismatch was
`infra/bootstrap/federation/00-preflight.sh`. No authorization result was
claimed and no PASS manifest was written.

The correction preserves the original P0-P4 baseline and freezes only those
seven named files at the accepted P7 hardening revision. Every other original
P0-P4 file remains byte-locked to the original baseline, so the P5 additive
boundary is not broadly rebased. A new source SHA and run ID are required for
the next clean-room attempt.
