# Phase 04 Build Log

## What Changed

- Enabled the platform ApplicationSet for the `east` workload cluster only.
- Added a generated `platform-east` control Application that manages ordered
  child Applications for cert-manager, Istio ambient, kube-prometheus-stack, and
  Kiali.
- Installed Istio `1.29.2` using upstream Helm charts for `base`, `istiod`,
  `cni`, and `ztunnel` with the ambient profile.
- Installed cert-manager `v1.20.2`, kube-prometheus-stack `84.0.1`, and Kiali
  `2.25.0`.
- Added a Phase 4 acceptance test that verifies the east platform apps,
  Istio ambient pods, Kiali reachability, no sidecars, and ztunnel mutual TLS
  metrics for an ambient-labeled test namespace.

## Surprises

- Istio's `istiod` Helm chart reads the workload cluster identity from
  `global.multiCluster.clusterName`, while the `ztunnel` chart uses
  `multiCluster.clusterName`. Leaving `istiod` at its default `Kubernetes`
  cluster ID caused ztunnel XDS authentication failures.
- The Kiali chart generates `login_token.signing_key` when it is not pinned,
  which left the Kiali ConfigMap perpetually OutOfSync under Argo CD.
- The ztunnel container is named `istio-proxy`, so the no-sidecar acceptance
  check has to detect injected sidecars via the `sidecar.istio.io/status`
  annotation rather than by container name.
- Re-seeding Gitea with a force-push can leave existing Argo CD Applications
  on a cached Git revision until their next refresh. The root-app bootstrap now
  requests a hard refresh for mesh-loop Applications after applying the root app.

## Deviations

- Phase 4 installs a trimmed kube-prometheus-stack configuration to preserve
  laptop footprint. Full dashboard polish remains for later observability/demo
  phases.

## Acceptance

- Run `make acceptance-phase04`.
