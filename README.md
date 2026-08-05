# mesh-loop

`mesh-loop` is a local, laptop-runnable five-cluster Istio sidecar federation
target. It preserves original SPIFFE workload identity across two independently
rooted business domains, uses explicit public-root binding and destination-owned
authorization, and is reconciled through GitOps with Argo CD.

## Current State

The canonical `mgmt`, `b01-a`, `b01-b`, `b02-a`, and `b02-b` target is
complete for its intended scope: a disposable local laptop demo. Live evidence
proves separate B01/B02 roots and trust domains, same-domain connectivity,
B01-to-B02 pass-through with the original SPIFFE principal, and the exact
`503 → 403 → 200 → sibling 403 → revoke 403` sequence. Production hardening,
mixed-version canaries, HA/SLO rehearsal, and repeated clean-room validation are
preserved engineering history, not demo completion gates.

The older three-cluster ambient demo is retired historical material. Its
`make up`, status, smoke, and restorability are not rollback requirements,
release blockers, or completion gates for the sidecar target. See
[Decision 0008](docs/decisions/0008-retire-ambient-release-gate.md).

## Five-cluster local demo

```sh
# Destructive only to the five-cluster federation target and its dedicated state:
make federation-demo-reset

# Drive the complete cross-domain proof and leave access revoked:
make federation-acceptance-p6

# Tear down only the federation target:
make federation-down
```

For the short operator narrative and expected outcomes, use the
[five-cluster demo script](docs/federation-demo-script.md).

## Prerequisites

The demo requires Docker, Kind, kubectl, curl, git, OpenSSL, `uv`, Node.js 20+,
npm, GNU-compatible `make`, and network access the first time pinned images,
manifests, charts, Gateway API CRDs, Go builder images, Python images, Python
packages, Node packages, and Playwright Chromium are pulled.

## Retired ambient commands (historical only)

These commands document the former ambient demo. Do not use their result as
five-cluster target acceptance:

```sh
make help
make doctor
make up
make demo
make acceptance-phase11
```

`make up` is idempotent. Re-running it reconciles the three Kind clusters and
MetalLB configuration.

## Retired demo lifecycle

The historical lifecycle was:

- `make doctor`: Phase 1 pre-flight host checks.
- `make up`: create three Kind clusters, install MetalLB, deploy Gitea,
  generate demo CA material, seed runtime Git, install Argo CD, register
  workload clusters, generate remote secrets, build/load sample app images,
  build/load the portal API and web images, seed the portal Gitea token Secret,
  apply the root app, and deploy ambient platforms plus sample apps and mesh
  policies to `east` and `west`.
- `make demo`: run pre-flight checks, reconcile `make up`, wait for the four
  demo URLs to answer through the mgmt ingress, manage `/etc/hosts` aliases
  non-interactively when possible, and print URLs and credentials.
- `make creds`: re-print the demo URLs, deep links, and the Argo CD admin
  password at any point during the demo.
- `make demo-hosts`: one-shot sudo step that adds the four `*.mesh.local`
  hostnames to `/etc/hosts`. Only needed once per machine.
- `make demo-zero-trust`: Playwright-driven acceptance test that proves the
  request, approve, deny, and revoke flow works end to end. Useful for
  regression coverage; the live demo (Scenes 3 and 4) is human-driven through
  the Portal UI per `docs/demo-script.md`.
- `make demo-call-trace`: run repeated `pricing` calls from a debug pod in the
  `checkout` namespace and print the responding cluster/pod.
- `make demo-failover`: approve east/west pricing grants through the portal,
  scale east `pricing` to zero, and prove a checkout curl loop stays at or
  above 99% success while responses come from west.
- `make demo-shift-90-10`, `make demo-shift-50-50`, and
  `make demo-shift-0-100`: commit the selected waypoint-backed pricing
  `HTTPRoute` preset to runtime Gitea, wait for Argo CD to reconcile it, and
  sample live checkout-to-pricing traffic until the observed east/west split
  matches the requested weights.
- `make status`: one-screen platform health: Argo CD synced/healthy counts,
  ambient namespace count and east-west gateway state per cluster, portal DB
  row counts, four demo URLs reachable, and current traffic-gen rate. Set
  `VERBOSE=1` for the full kubectl dump.
- `make smoke`: live-stack smoke check for Argo CD health, ambient namespaces,
  pricing waypoints, checkout reachability, and the four demo URLs. Intended to
  run after `make up`.
- `make pause`: stop Kind node containers while preserving cluster, Gitea,
  Argo CD, and portal state.
- `make resume`: restart paused Kind node containers, refresh the root app,
  and re-publish demo links if `make demo` had enabled them.
- `make reset-demo`: force-push the local GitOps baseline back into runtime
  Gitea, clear/reseed the portal SQLite DB, and wait for scene-zero sample apps,
  default-deny policies, traffic-gen, and the ingress stack.
- `make down`: remove demo host aliases when possible, and remove Kind clusters
  and Docker networks.
- `make nuke`: run `down`, remove local `mesh-loop/*` demo images, remove
  mesh-loop Docker volumes if any exist, and clear `.demo/`.

## Repository Layout

- `infra/`: Kind, MetalLB, Gitea, Argo CD bootstrap, and shared shell helpers.
- `gitops/`: manifests mirrored into local Gitea and reconciled by Argo CD.
- `portal/`: FastAPI backend and React/Vite frontend.
- `apps/`: source for the checkout, pricing, and inventory demo apps.
- `demos/`: scripted demo helpers for failover, traffic shifting, and tracing.
- `tests/`: smoke, end-to-end, and phase acceptance tests.
- [`docs/`](docs/README.md): current architecture, canonical target
  specification, demo script, runbook, decisions, and build log.

The three-cluster ambient environment is retired and is not a rollback target.
The implemented five-cluster sidecar target and its local-demo completion
contract are defined in the
[canonical implementation specification](docs/mesh-loop-implementation-spec.md).

## GitOps Model

The project source lives in this repository. At runtime, bootstrap scripts seed
a local Gitea repository with `gitops/`; Argo CD and the portal talk only to
that local Git server. Portal-generated commits are demo-local and are destroyed
by teardown.

In Phase 2 the seeded runtime repository is:

```text
http://gitea.local/mesh/gitops
```

That hostname is intentionally available inside the `mgmt` cluster.

Argo CD consumes that same in-cluster URL. The root application is
`mesh-loop-root` in the `argocd` namespace and syncs the `argocd/` tree from
runtime Gitea.

Generated demo secrets are part of the runtime Git seed, but not part of source
control. `infra/bootstrap/30-root-ca.sh` writes local CA manifests under
`gitops/platform/certs/` and cluster `cacerts/` paths. The
`infra/bootstrap/55-istio-remote-secrets.sh` script writes reciprocal Istio and
Kiali remote-secret manifests under `gitops/platform/<cluster>/remote-secrets/`,
then reseeds Gitea. Those YAML files are ignored by Git and recreated as needed
by `make up`.

## Security Notes

This is a local showcase, not a production platform. Bootstrap generates
demo-only CA private keys and remote-cluster kubeconfigs so Istio and Kiali can
run as a local multi-cluster system. The generated Secret manifests are ignored
by Git and must not be reused outside this local showcase. Authentication is out
of scope for v1; the portal uses a persona header for the demo flow.

Phase 7 also creates a demo-only Gitea access token in the Kubernetes Secret
`portal/portal-gitea-token`. The token is generated at bootstrap time and is
not committed to Git.

## Sample Apps

Phase 6 builds local images tagged `mesh-loop/<app>:0.1.0` and loads each image
into both workload clusters so portal-onboarded demo apps can target either
`east` or `west`:

- `checkout`: deployed only to `east`, exposed by a `LoadBalancer` service.
- `pricing`: deployed to both `east` and `west`.
- `inventory`: deployed to both `east` and `west`.

The app manifests live under `gitops/apps/<cluster>/<app>/` and are reconciled
by the `mesh-loop-apps` ApplicationSet. Each namespace is labeled for ambient
mode.

Phase 9 also seeds default-deny `AuthorizationPolicy` resources for `pricing`
under `gitops/mesh-policies/<cluster>/pricing/`. Scene zero denies direct
checkout-to-pricing calls while allowing only the pricing waypoint to reach
pricing pods. Access is restored only when the portal commits a caller-specific
grant into that same tree.

Phase 10 uses that same tree for demo traffic-shift presets. The
`demo-shift-*` targets commit `90-traffic-shift.yaml` under
`mesh-policies/<cluster>/pricing/`, then the existing mesh-policy ApplicationSet
reconciles the waypoint-enforced `HTTPRoute` and audit ConfigMap to the workload
clusters. The route attaches to the canonical `pricing` Service and weights the
global `pricing-east` and `pricing-west` backend Services.

`demo-failover` uses runtime Git to scale east `pricing` to zero, then restores
it to one replica in cleanup. The traffic source is a fresh debug pod in
`east/checkout` so stale workload certificates do not affect the failover
measurement.

## Portal Backend

The backend lives under `portal/api/`. It is a Python 3.12 FastAPI app
with SQLAlchemy, SQLite, Pydantic schemas, and a small Gitea HTTP client. The
GitOps deployment is `portal-api` on `mgmt`. The normal access path is through
`portal.mesh.local`; for direct API debugging, port-forward it with:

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
on `mgmt`. The normal access path is `http://portal.mesh.local/`; for direct UI
debugging, port-forward it with:

```sh
kubectl --context kind-mgmt -n portal port-forward svc/portal-web 23000:80
```

The web container serves static assets with Nginx and proxies `/api/*` to the
portal API service in the `portal` namespace.

## Executive Demo Links

`make demo` brings up the platform and routes the four demo URLs through an
ingress-nginx controller running on `mgmt`. The kind cluster publishes host
ports 80 and 443 so no `kubectl port-forward` is involved:

- Portal: `http://portal.mesh.local/`
- Argo CD: `http://argocd.mesh.local/`
- Kiali: `http://kiali.mesh.local/kiali/`
- Grafana: `http://grafana.mesh.local/`

Argo CD login is `admin` with the password printed by `make demo`. You can
also retrieve it with:

```sh
kubectl --context kind-mgmt -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 --decode
```

`make demo` does not require `sudo`. The only step that needs root is the
one-time `/etc/hosts` edit so the four `*.mesh.local` names resolve to
`127.0.0.1`. Run it once with `sudo make demo-hosts`. If you can't or don't
want to touch `/etc/hosts`, set `MESH_LOOP_SKIP_HOSTS=1` and reach the URLs
with explicit Host headers, e.g.:

```sh
curl -H 'Host: portal.mesh.local' http://127.0.0.1/
```

## Phase Roadmap

The authoritative roadmap is in `mesh-showcase-prd.md`, section 9. Each phase
must include code/config, Makefile updates, an acceptance script under
`tests/acceptance/`, and a build-log entry under `docs/build-log/`.

## Troubleshooting

Troubleshooting guidance is maintained in `docs/runbook.md`.

## Build Log

Build notes are recorded under `docs/build-log/`.
