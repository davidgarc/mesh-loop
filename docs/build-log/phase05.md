# Phase 05 Build Log

## What Changed

- Enabled the platform ApplicationSet for both workload clusters.
- Added a `west` platform slice mirroring `east`: cert-manager, Istio ambient,
  kube-prometheus-stack, and Kiali.
- Added Gateway API `v1.4.0` CRDs to local GitOps and installed them on both
  workload clusters before applying east-west Gateway resources.
- Configured Istio multi-primary, multi-network ambient settings:
  `meshID=mesh-loop`, per-cluster `global.network`, and ambient multi-network
  environment flags.
- Added Istio PodMonitors so kube-prometheus-stack scrapes `ztunnel` and
  `istiod`; Kiali graph data comes from Prometheus, not direct pod metrics.
- Added reciprocal Istio remote secrets and Kiali remote cluster secrets,
  generated during bootstrap and pushed to local Gitea before the root app syncs.
  The direct Kiali chart also receives the expected
  `kiali-multi-cluster-secret` so the remote kubeconfig is mounted into Kiali.
- Added `make acceptance-phase05`.

## Surprises

- Istio's ambient multi-network guide requires Gateway API CRDs before creating
  the ambient east-west `Gateway`, so Phase 5 vendors the pinned upstream CRD
  bundle into local GitOps instead of having Argo CD fetch public Git at runtime.
- The PRD acceptance asks for a service that only exists on `west` to be
  reachable by its Kubernetes DNS name. Istio's verification guide recommends
  creating the Service object in both clusters so CoreDNS succeeds everywhere;
  the stricter west-only Service shape failed at DNS resolution before traffic
  reached ztunnel.

## Deviations

- Remote cluster credentials are demo-only and generated from local workload
  cluster service account tokens. They are stored in GitOps Secret YAML for
  runtime visibility, matching the existing demo CA approach, and must not be
  reused outside this local showcase.
- The Phase 5 acceptance workload uses an east-side DNS-only Kubernetes Service
  stub with no east pods or endpoints. The backing workload exists only on
  `west`; the stub exists solely to satisfy Kubernetes DNS in line with the
  Istio 1.29 multi-network ambient verification guide.

## Acceptance

- Run `make acceptance-phase05`.
