# mesh-loop

`mesh-loop` is a local, laptop-runnable showcase for Istio ambient mode across
multiple Kubernetes clusters, bootstrapped by GitOps with ArgoCD, and managed
through a self-service portal for app onboarding and owner-approved app-to-app
access.

## Current Phase

This repository is at Phase 11: executive demo polish. `make up`
creates three Kind clusters, installs MetalLB, deploys local Gitea on `mgmt`,
generates demo-only mesh CA material and remote cluster credentials, builds and
loads local sample app, portal API, and portal web images, seeds a local
`mesh/gitops` repository, installs Argo CD, registers `east` and `west`,
applies the root app-of-apps, deploys ambient platform slices plus east-west
gateways to both workload clusters, deploys `checkout`, `pricing`, and
`inventory` plus default-deny pricing policies and Grafana dashboards through
ApplicationSets, and runs the portal backend and frontend on `mgmt`. Phase 11
adds reset/replay, managed demo port-forwards, host alias cleanup, and stronger
pause/resume/nuke lifecycle behavior.

## Prerequisites

Phase 11 requires Docker, Kind, kubectl, curl, git, OpenSSL, `uv`, Node.js 20+,
npm, GNU-compatible `make`, and network access the first time pinned images,
manifests, charts, Gateway API CRDs, Go builder images, Python images, Python
packages, Node packages, and Playwright Chromium are pulled.

## Quickstart

```sh
make help
make doctor
make up
make demo
make acceptance-phase11
```

`make up` is idempotent. Re-running it reconciles the three Kind clusters and
MetalLB configuration.

## Demo Lifecycle

The planned lifecycle is:

- `make doctor`: Phase 1 pre-flight host checks.
- `make up`: create three Kind clusters, install MetalLB, deploy Gitea,
  generate demo CA material, seed runtime Git, install Argo CD, register
  workload clusters, generate remote secrets, build/load sample app images,
  build/load the portal API and web images, seed the portal Gitea token Secret,
  apply the root app, and deploy ambient platforms plus sample apps and mesh
  policies to `east` and `west`.
- `make demo`: run pre-flight checks, reconcile `make up`, add demo host
  aliases when possible, start managed port-forwards, and print the exact URLs
  and demo-script pointer.
- `make demo-zero-trust`: run the Phase 9 request, approve, deny, and revoke
  access-flow demo.
- `make demo-call-trace`: run repeated `pricing` calls from a debug pod in the
  `checkout` namespace and print the responding cluster/pod.
- `make demo-failover`: approve east/west pricing grants through the portal,
  scale east `pricing` to zero, and prove a checkout curl loop stays at or
  above 99% success while responses come from west.
- `make demo-shift-90-10`, `make demo-shift-50-50`, and
  `make demo-shift-0-100`: commit the selected pricing `HTTPRoute` preset to
  runtime Gitea and wait for Argo CD to reconcile it.
- `make status`: print current cluster and MetalLB health.
- `make pause`: stop managed demo port-forwards and Kind node containers while
  preserving cluster, Gitea, Argo CD, and portal state.
- `make resume`: restart paused Kind node containers, refresh the root app, and
  restart demo port-forwards if `make demo` had enabled them.
- `make reset-demo`: force-push the source-controlled GitOps baseline back into
  runtime Gitea, clear/reseed the portal SQLite DB, and wait for scene-zero
  sample apps and default-deny policies.
- `make down`: stop demo port-forwards, remove demo host aliases when possible,
  and remove Kind clusters and Docker networks.
- `make nuke`: run `down`, remove local `mesh-loop/*` demo images, remove
  mesh-loop Docker volumes if any exist, and clear `.demo/`.

## Repository Layout

- `infra/`: Kind, MetalLB, Gitea, ArgoCD bootstrap, and shared shell helpers.
- `gitops/`: manifests mirrored into local Gitea and reconciled by ArgoCD.
- `portal/`: FastAPI backend and React/Vite frontend.
- `apps/`: source for the checkout, pricing, and inventory demo apps.
- `demos/`: scripted demo helpers for failover, traffic shifting, and tracing.
- `tests/`: smoke, end-to-end, and phase acceptance tests.
- `docs/`: architecture, demo script, runbook, decisions, and build log.

## GitOps Model

The project source lives in this repository. At runtime, bootstrap scripts will
seed a local Gitea repository with `gitops/`; ArgoCD and the portal will talk
only to that local Git server. Portal-generated commits are demo-local and are
destroyed by teardown.

In Phase 2 the seeded runtime repository is:

```text
http://gitea.local/mesh/gitops
```

That hostname is intentionally available inside the `mgmt` cluster.

Argo CD consumes that same in-cluster URL. The current root application is
`mesh-loop-root` in the `argocd` namespace.

## Security Notes

This is a local showcase, not a production platform. Phase 2 writes demo-only
CA private keys into Secret YAML under `gitops/platform/certs/`; Phase 5 writes
demo-only remote cluster credentials under `gitops/platform/*/remote-secrets/`.
Those files are intentionally marked as demo-only and must not be reused
outside this local showcase. Authentication is out of scope for v1; the portal
will use a persona header for the demo flow.

Phase 7 also creates a demo-only Gitea access token in the Kubernetes Secret
`portal/portal-gitea-token`. The token is generated at bootstrap time and is
not committed to Git.

## Sample Apps

Phase 6 builds local images tagged `mesh-loop/<app>:0.1.0` for:

- `checkout`: deployed only to `east`, exposed by a `LoadBalancer` service.
- `pricing`: deployed to both `east` and `west`.
- `inventory`: deployed to both `east` and `west`.

The app manifests live under `gitops/apps/<cluster>/<app>/` and are reconciled
by the `mesh-loop-apps` ApplicationSet. Each namespace is labeled for ambient
mode.

Phase 9 also seeds default-deny `AuthorizationPolicy` resources for `pricing`
under `gitops/mesh-policies/<cluster>/pricing/`. Access is restored only when
the portal commits a caller-specific grant into that same tree.

Phase 10 uses that same tree for demo traffic-shift presets. The
`demo-shift-*` targets commit `90-traffic-shift.yaml` under
`mesh-policies/<cluster>/pricing/`, then the existing mesh-policy ApplicationSet
reconciles the `HTTPRoute` and audit ConfigMap to the workload clusters.
`demo-failover` uses runtime Git to scale east `pricing` to zero, then restores
it to one replica in cleanup. The traffic source is a fresh debug pod in
`east/checkout` so stale workload certificates do not affect the failover
measurement.

## Portal Backend

The backend lives under `portal/api/`. It is a Python 3.12 FastAPI app
with SQLAlchemy, SQLite, Pydantic schemas, and a small Gitea HTTP client. The
GitOps deployment is `portal-api` on `mgmt`; port-forward it with:

```sh
kubectl --context kind-mgmt -n portal port-forward svc/portal-api 28080:80
```

`POST /apps` accepts `name`, `owner`, `namespace`, `cluster`, `image`, `port`,
and `replicas`, commits a generated ambient Namespace, Deployment, and Service
to `gitops/apps/<cluster>/<name>/app.yaml` in Gitea, and stores metadata in
SQLite. `GET /apps` and `GET /catalog` include the seeded sample apps. The
`access-requests` routes support submit, approve, deny, and revoke; approval
commits `gitops/mesh-policies/<callee-cluster>/<callee-app>/from-<caller>.yaml`
and revocation removes it.

## Portal Frontend

The frontend lives under `portal/web/`. It is a React 18, Vite,
Tailwind, TanStack Query, and shadcn-style component SPA with three screens:
Apps, Access Requests, and Catalog. The Access Requests screen submits requests
and exposes approve, deny, and revoke actions; the Catalog app detail shows
active grants with a callee-side revoke action and can open the request form
with the selected app prefilled as caller. The GitOps deployment is `portal-web`
on `mgmt`; port-forward it with:

```sh
kubectl --context kind-mgmt -n portal port-forward svc/portal-web 23000:80
```

The web container serves static assets with Nginx and proxies `/api/*` to the
portal API service in the `portal` namespace.

## Executive Demo Links

`make demo` starts managed port-forwards and records their PIDs under
`.demo/port-forwards/`:

- Portal: `http://portal.mesh.local:23000/` or `http://127.0.0.1:23000/`
- Argo CD: `http://argocd.mesh.local:23080/` or `http://127.0.0.1:23080/`
- Kiali: `http://kiali.mesh.local:20001/kiali/` or `http://127.0.0.1:20001/kiali/`
- Grafana: `http://grafana.mesh.local:23001/` or `http://127.0.0.1:23001/`

If `/etc/hosts` cannot be updated without an interactive sudo prompt, the
script leaves the host file unchanged and the localhost URLs remain valid. Set
`MESH_LOOP_SKIP_HOSTS=1` to force localhost-only behavior.

## Phase Roadmap

The authoritative roadmap is in `mesh-showcase-prd.md`, section 9. Each phase
must include code/config, Makefile updates, an acceptance script under
`tests/acceptance/`, and a build-log entry under `docs/build-log/`.

## Troubleshooting

Troubleshooting guidance will be maintained in `docs/runbook.md` as the
platform is implemented.

## Build Log

Build notes are recorded under `docs/build-log/`.
