# P2 management boundary

P2 intentionally reconciles no workload, Istio, PKI, or mesh-discovery object
to `mgmt`. The cluster remains control-only and holds no workload issuer key or
remote-secret kubeconfig.
