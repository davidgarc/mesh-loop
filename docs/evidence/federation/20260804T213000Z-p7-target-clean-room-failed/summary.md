# P7 target-only clean-room runtime Git publication failure

- Run ID: `20260804T213000Z-p7-target-clean-room`
- Target source: `e8c2fd141b86263ecbeeb1f8a25298d6bd66693f`
- Result: `FAIL-CLOSED`
- Failed step: `runtime-git-bootstrap`

The run passed exact target nuke, P0/P1, PKI, all eight same-domain routes,
full-cluster failover and stable-generation recovery, P3 apply/rollback/reapply,
and P4 apply/rollback/reapply. The strengthened MetalLB generation gate passed
on both restarted clusters. Retained non-target `east`/`west` clusters and
`mesh-east`/`mesh-west` networks remained outside the lifecycle scope.

Management bootstrap then created a valid local runtime commit, but all four
Argo Applications remained `Unknown`. Read-only inspection proved the
in-cluster bare repository had symbolic `HEAD` set to `refs/heads/main` but no
published refs; Argo consequently reported `remote repository is empty`.
The lifecycle timed out, retained live state, and wrote no PASS manifest.

The source correction makes publication an explicit bounded gate. It retries
the push, queries the remote `refs/heads/main`, and returns success only when
that ref exactly equals the local immutable revision. This also prevents a
failed push inside command substitution from being masked by later logging or
output. A new source SHA and run ID are required for the next clean-room
attempt.
