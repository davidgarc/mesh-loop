# Runbook

## Phase 1 Checks

- `make doctor` verifies Docker, Kind, kubectl, and Docker daemon reachability.
- `make status` prints node status and MetalLB resources for each cluster.
- `make down && make up` recreates the Phase 1 environment from scratch.

## Phase 2 Checks

- `make acceptance-phase02` verifies Gitea clone access from inside `mgmt` and
  validates a test certificate against the generated demo CA chain.
- Gitea runs in namespace `mesh-git` on `kind-mgmt`.
- The in-cluster Git URL is `http://gitea.local/mesh/gitops`.

## Phase 3 Checks

- `make acceptance-phase03` verifies Argo CD readiness, workload cluster
  registration, root app health, and no generated child Applications.
- Argo CD runs in namespace `argocd` on `kind-mgmt`.
- The root app is `mesh-loop-root`.

## Common Issues

- If Docker network creation fails with an overlap error, another local Docker
  network is already using one of `10.201.0.0/16`, `10.202.0.0/16`, or
  `10.203.0.0/16`.
- If MetalLB pods are pending, run `make status` and inspect the
  `metallb-system` namespace in the affected cluster.
- If Gitea API setup fails, check `kubectl --context kind-mgmt -n mesh-git logs
  deploy/gitea`.
- If `gitea.local` does not resolve from a pod, check the ExternalName service
  with `kubectl --context kind-mgmt -n local get service gitea`.
- If the root app is not syncing, inspect it with `kubectl --context kind-mgmt
  -n argocd describe application mesh-loop-root`.
- If cluster registration fails, verify `argocd-cluster-east` and
  `argocd-cluster-west` exist in the `argocd` namespace.
