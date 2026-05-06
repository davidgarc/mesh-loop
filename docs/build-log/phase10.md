# Phase 10 - Failover and Traffic Shifting

## What Changed

- Implemented `make demo-failover` and `make demo-call-trace` with traffic from
  a debug pod in the `checkout` namespace to `pricing`.
- Implemented `make demo-shift-90-10`, `make demo-shift-50-50`, and
  `make demo-shift-0-100`. The scripts commit preset `HTTPRoute` manifests to
  runtime Gitea under `mesh-policies/<cluster>/pricing/` and wait for Argo CD
  to reconcile them.
- Added `pricing-waypoint` to both workload clusters, enrolled the canonical
  and cluster-specific pricing Services to the waypoint, and made the
  traffic-shift scripts fail if the waypoint or accepted `HTTPRoute` status is
  missing.
- Added baseline pricing policies so ztunnel only admits waypoint-to-pod
  traffic while the waypoint denies unmatched callers at the Service layer.
- Added Phase 10 Grafana dashboard ConfigMaps for cross-cluster traffic,
  zero-trust denials, and access grants, and enabled the kube-prometheus-stack
  Grafana dashboard sidecar.
- Added `tests/acceptance/phase10.sh`.

## What Surprised Me

- The failover demo needs grants for both east and west `pricing`; otherwise
  the Phase 9 default-deny policy correctly blocks remote failover traffic.
- Long-lived local clusters can have stale workload, ztunnel, or gateway
  certificates after pause/resume cycles, so the failover script restarts
  ztunnel, the east-west gateway, and pricing deployments before measuring
  traffic.
- Argo CD self-heal restores an imperative `kubectl scale` during the call
  loop, so the script changes the east pricing replica count in runtime Git and
  lets Argo CD perform the scale-down.
- Ambient ztunnel was sufficient for secure L4 reachability, but not for the
  requested HTTPRoute weights. The traffic-shift demo needed a synchronized
  waypoint and service-enrollment model in both clusters.

## Deviations

- The access-grants dashboard is provisioned now, but the portal does not yet
  export Prometheus metrics from SQLite. The dashboard includes the GitOps/DB
  source note and a placeholder stat until portal metrics are added.
