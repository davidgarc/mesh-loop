# Retired ambient baseline interruption record

- Run ID: `20260804T193000Z-p7-clean-room`
- Original target source: `7e359a950ec01f9328c47d7f3e15bcd47b418d73`
- Historical ambient source: `2228362abe9a8c14995b299fffe6e5f58bae6c56`
- Result: `INTERRUPTED-RETIRED`

The approved clean-room command first removed exactly the five federation
clusters, seven federation networks, and ignored `.demo/federation` state. Its
obsolete ambient rollback step then created `mgmt`, `east`, and `west` and began
the legacy demo bootstrap. Owner direction retired that demo as a rollback and
completion gate before its demo/status/smoke sequence completed. The command was
interrupted with exit `130`; no ambient acceptance result is claimed.

The five-cluster target rebuild had not begun. The source implementation and
committed federation evidence remained intact. Continuation is governed by
[Decision 0008](../../../decisions/0008-retire-ambient-release-gate.md): remove
only the aborted rehearsal's conflicting non-target `mgmt` and `mesh-mgmt`,
preserve `east`/`west` and their networks, then run the revised target-only
clean-room lifecycle under a new immutable source SHA and run ID.
