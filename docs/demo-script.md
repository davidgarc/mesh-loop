# Demo Script

This is the current executive walkthrough for the runnable phases. Commands are
intended to be run from the repository root.

## Scene 1 - One Command, Whole Platform

Command:

```sh
make up
make status
```

Talking point: "One command brought up the management cluster, two workload
clusters, local Git, Argo CD, Istio ambient, observability, sample apps, and the
portal. From here Argo CD is the actor reconciling workload state."

## Scene 2 - Self-Service Onboarding

Command:

```sh
kubectl --context kind-mgmt -n portal port-forward svc/portal-web 23000:80
```

Open `http://127.0.0.1:23000`, select Apps, and onboard a demo app.

Talking point: "The portal writes Kubernetes manifests into runtime Git. Argo CD
turns that into a namespace, Deployment, and Service without a human applying
YAML to the workload cluster."

## Scene 3 - Secure By Default

Command:

```sh
make demo-zero-trust
```

Talking point: "A new mesh workload cannot call pricing until an owner-approved
grant exists. The deny happens in the mesh, not inside application code."

## Scene 4 - Brokered Access

Use the Access Requests screen during `make demo-zero-trust`, or let the script
drive the same browser flow.

Talking point: "The pricing owner approves the request. The portal commits a
tight AuthorizationPolicy to Git, Argo CD syncs it, and the same traffic starts
working."

## Scene 5 - Service Discovery Does Not Care Where Things Live

Command:

```sh
make demo-call-trace
make demo-failover
```

Talking point: "The caller uses the same in-mesh service name. When east pricing
is scaled to zero, calls from checkout keep succeeding and the responding pod
identity moves to west."

## Scene 6 - Traffic Is A Control Plane

Command:

```sh
make demo-shift-90-10
make demo-shift-50-50
make demo-shift-0-100
```

Talking point: "The traffic-shift presets are committed to the same GitOps
policy tree and reconciled by Argo CD. The Grafana dashboards are also
GitOps-managed, so traffic control and traffic visibility are platform
capabilities rather than app-team scripts."
