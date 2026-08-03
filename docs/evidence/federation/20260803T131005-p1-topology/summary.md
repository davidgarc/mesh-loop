# P1 isolated five-cluster topology acceptance

- Run ID: `20260803T131005-p1-topology`
- Date/time zone: 2026-08-03, America/Chicago
- Baseline Git SHA: `2228362abe9a8c14995b299fffe6e5f58bae6c56`
- P0 evidence commit: `d61dc1982bf4be6e649a9ab6da5081f2936c632c`
- P1 candidate commit: `b5395c3`
- Worktree state: clean before live startup; only the accepted bounded-race test fix and this summary changed afterward
- Host: Docker `29.6.2`, Linux/aarch64, 10 CPUs, 16.7 GB memory

## Selected pins

| Component | Pin |
| --- | --- |
| Kind | `v0.31.0` |
| Kubernetes node | `kindest/node:v1.35.0@sha256:452d707d4862f52530247495d180205e029056831160e22870e37e3f6c1ac31f` |
| Istio target | `1.30.3` |
| Gateway API target | `v1.5.1` |
| MetalLB target | `v0.15.3` |
| Argo CD target | `v3.3.7` |

P1 records dependent-component pins but installs none of them. The workload
clusters are intentionally empty until P2.

## Static and fail-closed gates

`tests/federation/static.sh`, shell syntax, ShellCheck, YAML parsing,
`git diff --check`, baseline file-object verification, and the existing Phase 0
acceptance all passed. Legacy Make target dry-run recipes matched the baseline.
No tracked private-key PEM, kubeconfig client key, bearer token, ambient label,
ztunnel, waypoint, or trust-domain alias was present in the P1 target paths.

PATH-shim tests proved that `east` and `west` baseline inventories fail before
mutation. All 30 non-empty proper target subsets also failed before mutation;
an unmarked `mgmt` was treated as baseline/unknown, while other subsets were
reported as partial targets. No shim observed a Docker, Kind, or kubectl
mutation.

## Live topology

Pre-run Kind inventory was empty. Only default/unrelated Docker networks were
present. `make federation-up` created exactly:

| Cluster | Cluster UID | Role/domain | Docker network | Subnet |
| --- | --- | --- | --- | --- |
| `mgmt` | `895ecba8-6a44-404d-acc7-5de2429d9b46` | management/none | `mesh-loop-federation-mgmt` | `10.211.0.0/16` |
| `b01-a` | `c9d8f50a-37f2-4249-965c-ef73b7e1a826` | workload/B01 | `mesh-loop-federation-b01-a` | `10.212.0.0/16` |
| `b01-b` | `e40fbe1f-95d1-4b07-bc57-f7b5fc63f8a6` | workload/B01 | `mesh-loop-federation-b01-b` | `10.213.0.0/16` |
| `b02-a` | `040b6ddd-4c92-4940-a237-33f405095302` | workload/B02 | `mesh-loop-federation-b02-a` | `10.214.0.0/16` |
| `b02-b` | `c4cc18a7-f7d8-4010-ada4-c44a6994b368` | workload/B02 | `mesh-loop-federation-b02-b` | `10.215.0.0/16` |

Every cluster had one Ready, digest-pinned control-plane node and exactly one
container attached to its dedicated network.

## Custody and mode evidence

`mgmt` reported zero non-control pods, zero application services, zero
suspicious or opaque secrets, and zero remote-secret labels. Across all five
clusters:

- no non-system workload pod existed;
- no namespace was ambient-enrolled;
- no ztunnel or waypoint pod existed;
- `istio-system` was absent;
- no CA, root, intermediate, `cacerts`, kubeconfig, or remote-secret candidate
  appeared by name or data-key metadata; and
- no Istio multicluster credential existed.

At P1, this proves a clean sidecar-intended substrate and absence of premature
trust/discovery state. Positive sidecar, mesh-ID, trust-domain, and same-domain
connectivity proof belongs to P2.

## Runtime gate and diagnosed retry

The first immediate acceptance pass reported `b02-b` nonconforming after its
node was Ready. Read-only diagnosis seconds later showed the exact pinned image,
Kind ownership label, network attachment, subnet, and Ready node. The test was
changed to poll that combined read-only predicate for at most 30 seconds. It
never creates, repairs, reattaches, or rewrites a target. The unchanged runtime
then passed the complete P1 acceptance gate.

## Cleanup and decision

`tests/federation/cleanup.sh` printed the exact five-cluster/five-network plan,
deleted only those resources, and proved non-target inventory parity. Final
Kind inventory was empty and only the same default/unrelated Docker networks
remained.

P1 is **accepted**. P2 may begin with independent B01/B02 PKI and same-domain
sidecar multicluster work. No P3 trust exchange, import/export, or authorization
work is authorized by this checkpoint.
