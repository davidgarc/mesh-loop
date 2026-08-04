# P7 target-only clean-room post-restart generation failure

- Run ID: `20260804T210000Z-p7-target-clean-room`
- Target source: `5be0a7e949673ae30c9416244133366d3ec8d693`
- Result: `FAIL-CLOSED`
- Failed step: `p3-apply`

The run passed exact target nuke, P0/P1, PKI, same-domain remote discovery,
identity, and full-cluster failover/recovery. The first bounded MetalLB webhook
probe also passed after `b02-a` returned. P3 then stopped when both MetalLB
validation webhooks refused connections; no P3 acceptance or later phase was
claimed.

Events proved the API had briefly exposed the pre-stop Ready pod status. After
that sample, kubelet reported `SandboxChanged`, recreated both MetalLB pod
sandboxes, and restarted the controller and speaker. The controller had restart
count `2`; its webhook began serving only after the failed P3 request. This was
a pod-generation race, not invalid target intent.

The replacement gate captures controller and speaker container IDs before
cluster loss. After restart it requires both Ready IDs to change, then requires
three consecutive, time-bounded, non-mutating server-side validation dry-runs
while those exact IDs remain stable. Any generation change resets the success
count. Later phases cannot begin on stale pod status or a flapping webhook.
