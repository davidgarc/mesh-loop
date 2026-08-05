# P7 target-only clean-room terminal-revision validator failure

- Run ID: `20260804T205725Z-p7-target-clean-room`
- Target source: `4413a1a49599a8029de57992e3870661bc5dfd40`
- Lifecycle result: `PASS`
- Final validator result: `FAIL-CLOSED`

The target-only lifecycle reproduced P0-P6 from an exact clean boundary,
preserved non-target inventory, completed all rollback/reapply checks, and
retained the five-cluster target in secure-revoked state. Runtime Git bootstrap
and all four Argo Applications first reconciled at
`78d47a2154fbddd5f5fdf249c7528b215fbe323d`. P5 and P6 then intentionally
advanced remote desired state. The host worktree stopped at P5 G4 revision
`e9af2f56f3a11490883530445853168c31383108`, while P6 portal actions advanced
Gitea and all four Argo Applications to terminal revoked revision
`c1be2064c594bfffcb02cdc3822e4455337c8769`.

The lifecycle manifest incorrectly stored the bootstrap revision as
`runtimeRevision`. The separate validator compared that field with live
terminal Git, reported `live runtime Git revision differs from the clean-room
manifest`, and exited before producing a validator PASS. The lifecycle PASS is
therefore not final acceptance.

The correction records bootstrap and terminal revisions separately. After P6,
it fetches exact remote `main` through a temporary target Git port-forward,
requires a clean fast-forward of the host worktree, re-runs four-Application
management acceptance, and requires remote, local, and Argo state to agree on a
strict descendant of bootstrap. The validator independently enforces the same
relationship. A new source SHA and full clean-room run are required.
