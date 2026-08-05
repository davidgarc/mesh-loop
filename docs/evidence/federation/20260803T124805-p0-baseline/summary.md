# P0 ambient rollback baseline acceptance

- Run ID: `20260803T124805-p0-baseline`
- Date/time zone: 2026-08-03, America/Chicago
- Baseline Git SHA: `2228362abe9a8c14995b299fffe6e5f58bae6c56`
- Baseline worktree: clean before and after the run
- Host: Docker `29.6.2`, Linux/aarch64 engine; Kind `v0.31.0`; kubectl client `v1.35.0`; istioctl client `1.30.2`
- Scope: unchanged three-cluster ambient rollback baseline only

## Immutable baseline boundary

The live run used a clean detached worktree at the exact baseline SHA. The
following Git objects are the frozen rollback boundary:

| Path | Git object |
| --- | --- |
| `Makefile` | `f8630bddb6e4143e5b23b53034d4f74fa2182b80` |
| `infra/kind` | `ac3c596669c153697ba7b051940a7195f84267bb` |
| `infra/bootstrap` | `7cda1dd146dd46beac5e1d80d36e20cf0ff72a50` |
| `infra/lib` | `73accc9ca7e525d66223673c9f646a9c89cd431d` |
| `gitops/platform` | `5b90f28a1ab020e395e1fe81657d1f10feac0797` |
| `gitops/apps` | `62195c8480674b2586678ec4c7fc3f3c634fbb4a` |
| `gitops/mesh-policies` | `4eb7bec160f1cd48414b94934aa21f0bada14829` |
| `demos` | `c2fa537a8f18e0aeddbe88d572cba56a67fb206b` |
| `tests/acceptance` | `ee83265570131158cc62388b6bbe6f934deb489c` |
| `tests/smoke.sh` | `361bfebc3566fb095c23da65f8460c38a2ad8e59` |

## Commands and result

```text
make acceptance-phase00
PASS phase00 scaffold acceptance

make up
MESH_LOOP_SKIP_HOSTS=1 make demo
NO_COLOR=1 make status
make smoke
make down
```

The live status reported `41/41` Argo CD applications Synced and Healthy,
four ambient namespaces in each workload cluster, both east-west gateways
healthy, five portal applications with zero access requests, and all four demo
URLs reachable.

The smoke gate passed all assertions: `mgmt`, `east`, and `west` were reachable;
required Argo applications were healthy; checkout and pricing namespaces were
ambient-labeled with no sidecars; pricing waypoints were programmed; checkout
returned the `east` marker; and all four management ingress URLs responded.

## Inventory and teardown

Before startup there were no Kind clusters. The pre-existing Docker networks
were `mesh-mgmt`, `mesh-east`, and `mesh-west` plus unrelated/default networks.
The accepted live inventory contained exactly `mgmt`, `east`, and `west`.

`make down` then removed only `west`, `east`, and `mgmt` and their three
`mesh-*` networks. The final Kind inventory was empty; only default/unrelated
Docker networks remained. The baseline worktree stayed Git-clean.

## Decision

P0 is **accepted**. The three-cluster ambient demo is a reproducible rollback
baseline and remains immutable. P1 must use only additive `federation-*` paths
and must refuse to start while any baseline cluster exists.
