# P7 target-only clean-room failed run

- Run ID: `20260804T200000Z-p7-target-clean-room`
- Target source: `fa6c513fde827d6183994294995b2cac6daa919b`
- Result: `FAIL-CLOSED`
- Failed step: `p3-reapply`

The revised target-only lifecycle passed P0 static gates, exact target nuke,
P1 topology, P2 PKI/in-domain multicluster acceptance, initial P3 negative-TLS
acceptance, P3 rollback, and the complete P2 re-acceptance matrix. Retained
legacy `east`/`west` clusters and `mesh-east`/`mesh-west` networks remained out
of scope and unchanged.

Immediately after P2 restarted `b02-a`, the node, Istiod, workload, and remote
route gates recovered, but P3 reapply reached MetalLB before its validating
webhook accepted connections. Kubernetes returned `connect: connection refused`
for both the `IPAddressPool` and `L2Advertisement` validation webhooks. The
lifecycle exited `2`, retained the target for diagnosis, and wrote no PASS
manifest.

Read-only inspection showed the MetalLB controller and webhook endpoint became
available after the failure. The source correction adds a bounded, non-mutating
server-side dry-run against the real MetalLB validation webhook after each P2
cluster restart. Later phases cannot begin until that webhook succeeds. A new
source SHA and run ID are required for the next clean-room attempt.
