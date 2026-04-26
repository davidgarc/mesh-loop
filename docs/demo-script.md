# Demo Script

This is the Phase 11 executive walkthrough. It assumes a terminal at the
repository root and uses only the commands listed here.

## Prep

Command:

```sh
make reset-demo
make demo
```

Open these tabs from the URLs printed by `make demo`:

- Portal: `http://portal.mesh.local:23000/` or `http://127.0.0.1:23000/`
- Argo CD: `http://argocd.mesh.local:23080/` or `http://127.0.0.1:23080/`
- Kiali: `http://kiali.mesh.local:20001/kiali/` or `http://127.0.0.1:20001/kiali/`
- Grafana: `http://grafana.mesh.local:23001/` or `http://127.0.0.1:23001/`

Use the Kiali graph with namespaces `checkout,pricing,inventory` to keep the
view focused on the business services.

## Scene 1 - One Command, Whole Platform

Command:

```sh
make status
```

Show Argo CD first: root app, platform apps, app apps, and mesh-policy apps are
Synced and Healthy.

Talking point: "This was built by one local command. Three Kind clusters, local
Git, Argo CD, Istio ambient, observability, sample apps, and the portal are all
running. From this point on, Argo CD is the actor changing the workload
clusters."

## Scene 2 - Self-Service Onboarding

Command:

```sh
make reset-demo
```

In Portal, open Apps and onboard a small demo app:

- Name: `loyalty`
- Owner: `team-commerce`
- Namespace: `loyalty`
- Cluster: `east`
- Image: `mesh-loop/checkout:0.1.0`
- Port: `8080`
- Replicas: `1`

Then show the app in Portal and Argo CD as `app-east-loyalty`.

Talking point: "The portal writes Kubernetes manifests into runtime Git. Argo CD
turns that into a namespace, Deployment, and Service. No one applied YAML to the
workload cluster."

## Scene 3 - Secure By Default

Command:

```sh
make demo-zero-trust
```

Watch the output until it proves checkout cannot call pricing before approval.

Talking point: "Zero trust is the default state. A workload can be present in
the mesh and still be unable to call another app until the owner approves that
specific edge."

## Scene 4 - Brokered Access

Continue the same command:

```sh
make demo-zero-trust
```

Show the Portal Access Requests screen while the browser automation submits and
approves checkout to pricing. Then show the generated grant in Argo CD under
`mesh-policy-east-pricing`.

Talking point: "The pricing owner approves the request. The portal commits a
tight AuthorizationPolicy to Git, Argo CD syncs it, and the exact same traffic
starts working. Deny and revoke are part of the same control loop."

## Scene 5 - Service Discovery Does Not Care Where Things Live

Command:

```sh
make demo-call-trace
make demo-failover
```

Show the `/whoami` output before failover, then the 120-call failover loop.

Talking point: "The caller uses the same in-mesh service name. When east pricing
is scaled to zero through GitOps, checkout keeps calling pricing and the
responding pod identity moves to west."

## Scene 6 - Traffic Is A Control Plane

Command:

```sh
make demo-shift-90-10
make demo-shift-50-50
make demo-shift-0-100
```

Open Grafana and show the Mesh Loop dashboards.

Talking point: "The traffic-shift presets are committed to the same GitOps
policy tree and reconciled by Argo CD. Traffic control and traffic visibility
are platform primitives, not app-team scripts."

## Reset And Replay

Command:

```sh
make reset-demo
```

Talking point: "The whole story can be replayed. Runtime Git returns to the
source-controlled baseline, the portal database is reseeded to scene zero, and
Argo CD reconciles the clusters back."

## Pause And Resume

Command:

```sh
make pause
sleep 60
make resume
```

Talking point: "For a laptop demo, state can survive a sleep break. Resume
starts the Kind nodes, refreshes Argo CD, and restores the demo links."
