# Architecture

## Topology at a glance

```mermaid
flowchart LR
    user(["Presenter / Audience<br/>browser"])

    subgraph host["host laptop (Docker Desktop)"]
        subgraph mgmt["kind cluster: <b>mgmt</b><br/>(mesh-mgmt 10.201.0.0/16)"]
            ingress["ingress-nginx<br/>:80 :443"]
            argocd["Argo CD"]
            gitea[("Gitea<br/>runtime Git")]
            portal_web["portal-web"]
            portal_api["portal-api<br/>SQLite"]
            bridges["ingress-bridges<br/>(Service+Endpoints<br/>to east MetalLB)"]
        end

        subgraph east["kind cluster: <b>east</b><br/>(mesh-east 10.202.0.0/16)"]
            east_istiod["istiod<br/>+ ztunnel + waypoint-less"]
            east_ewgw["east-west<br/>gateway<br/>10.202.255.201"]
            east_apps["checkout · pricing · inventory"]
            east_obs["Kiali :20001<br/>Grafana :80"]
            east_tg["traffic-gen<br/>(curl loop)"]
        end

        subgraph west["kind cluster: <b>west</b><br/>(mesh-west 10.203.0.0/16)"]
            west_istiod["istiod<br/>+ ztunnel"]
            west_ewgw["east-west<br/>gateway"]
            west_apps["pricing · inventory"]
        end
    end

    user -- "portal/argocd/kiali/grafana<br/>.mesh.local :80" --> ingress
    ingress --> portal_web
    ingress --> argocd
    ingress --> bridges
    bridges -. via mesh-east<br/>Docker network .-> east_obs

    portal_web --> portal_api
    portal_api -- "commit YAML" --> gitea
    argocd -- "watch + apply" --> gitea
    argocd -- "apply (kubeconfig)" --> east
    argocd -- "apply (kubeconfig)" --> west

    east_tg -- "GET /checkout (every 2s)" --> east_apps
    east_apps -- "ambient mTLS" --> east_apps
    east_apps -- "cross-cluster<br/>(east-west gateway)" --> west_ewgw
    west_ewgw --> west_apps

    east_istiod -- "remote secret" --> west
    west_istiod -- "remote secret" --> east

    classDef cluster fill:#0f172a,stroke:#334155,color:#fff
    classDef host_box fill:#1e293b,stroke:#475569,color:#fff
    class mgmt,east,west cluster
    class host host_box
```

Key flows:

- **GitOps loop:** Portal → Gitea → Argo CD → workload clusters. The user
  never runs `kubectl apply`.
- **Ingress flow:** Browser → host port 80 → `ingress-nginx` on mgmt →
  in-cluster Service (portal/argocd) **or** `ingress-bridges` Service →
  east cluster's MetalLB IP for kiali/grafana.
- **Mesh data plane:** Same in-cluster DNS name from any caller. ztunnel
  decides locality; cross-cluster traffic flows through the east-west
  gateway. There's a continuous `traffic-gen` source so Kiali never sleeps.

## Phase build-up

Phase 1 creates three Kind clusters, each attached to its own Docker network.
MetalLB runs in L2 mode on each cluster, with address pools derived from the
corresponding Docker network subnet.

Phase 2 adds local runtime Git on the management cluster. Bootstrap scripts
deploy Gitea, create the `mesh/gitops` repo, generate demo-only CA Secret
manifests, and push the local `gitops/` tree into Gitea.

Phase 3 adds Argo CD on `mgmt`, registers `east` and `west` as managed
clusters, and applies the root app-of-apps from the local Gitea repository.

Phase 4 enables the platform ApplicationSet for `east` only. It installs
cert-manager, Istio ambient mode, kube-prometheus-stack, and Kiali via Argo CD.

Phase 5 enables the same platform slice on `west`, adds Gateway API CRDs,
ambient east-west Gateways, reciprocal Istio remote secrets, and Kiali remote
cluster credentials. Both workload clusters remain multi-primary: each runs its
own `istiod`, CNI, and ztunnel.

Phase 6 adds the first GitOps-managed workloads: `checkout` on `east`, plus
`pricing` and `inventory` on both workload clusters. The app images are built
locally and loaded into Kind during bootstrap; Kubernetes manifests are still
reconciled only through Argo CD.

Phase 7 adds the portal backend on `mgmt`. Bootstrap builds and loads the
FastAPI image, generates a demo-only Gitea PAT into a Kubernetes Secret, and
Argo CD deploys the API from `platform/mgmt/portal-api`. The API commits
portal-generated app manifests back to the runtime Gitea repo.

Phase 8 adds the React portal frontend on `mgmt`. Bootstrap builds and loads a
static Nginx image; Argo CD deploys it from `platform/mgmt/portal-web`. Browser
traffic hits `portal-web`, which proxies `/api/*` to `portal-api`.

Phase 9 completes the access-request flow. The portal API records requests in
SQLite, commits approved grants into `gitops/mesh-policies/<cluster>/<app>/`,
and deletes those grants on revocation. The `mesh-loop-policies` ApplicationSet
reconciles default-deny and caller-specific `AuthorizationPolicy` resources to
the workload clusters.

Phase 10 adds scripted cross-cluster failover and traffic-shift presets.
`demo-failover` uses the portal API to approve checkout-to-pricing grants in
both workload clusters, then commits east `pricing` to zero replicas in runtime
Git and measures calls from a debug pod in east `checkout`. `demo-shift-*`
writes preset `HTTPRoute` manifests into the same runtime Git policy tree and
lets Argo CD reconcile the visible routing intent. Grafana dashboard ConfigMaps
are GitOps-managed from each cluster's `platform/<cluster>/observability` path.

Phase 11 adds the executive lifecycle wrapper. `make demo` starts managed
port-forwards for Portal, Argo CD, Kiali, and Grafana and records them under
`.demo/`; `make reset-demo` force-pushes the local GitOps baseline back into
runtime Gitea and recreates the portal database; `pause`/`resume` preserve
state and restore demo links; `down`/`nuke` remove host, container, network,
image, and `.demo` artifacts.

Phases 12-15 add request-token authorization. A demo-only `mesh-token-issuer`
publishes JWKS and mints user and GitHub Actions-like OIDC fixtures. End-user
traffic enters through the east `mesh-authz-ingress` Gateway, checkout forwards
the original bearer token, downstream waypoints revalidate scopes, and
inventory performs a small tenant/customer authorization check in app code. The
machine-token demo uses the same ingress Gateway to validate fake GitHub
Actions repository/ref/environment claims before routing to pricing.

```mermaid
flowchart LR
  GitHub[Project repo] --> Bootstrap[Bootstrap scripts]
  Bootstrap --> Gitea[Local Gitea on mgmt]
  Gitea --> ArgoCD[ArgoCD on mgmt]
  ArgoCD --> East[east workload cluster]
  ArgoCD --> West[west workload cluster]
  East <-->|HBONE through east-west gateways| West
  East --> Checkout[checkout]
  East --> PricingEast[pricing east]
  West --> PricingWest[pricing west]
  ArgoCD --> PortalAPI[Portal API on mgmt]
  ArgoCD --> PortalWeb[Portal Web on mgmt]
  PortalWeb -->|/api proxy| PortalAPI
  PortalAPI -->|Gitea HTTP API| Gitea
  PortalAPI -->|SQLite PVC| PortalDB[(portal.db)]
  PortalAPI -->|approved grants| PolicyTree[mesh-policies]
  PolicyTree -->|ApplicationSet| East
  PolicyTree -->|ApplicationSet| West
  DemoShift[demo-shift-*] -->|Gitea contents API| Gitea
  DemoFailover[demo-failover] -->|GitOps scale east pricing to zero| Gitea
  DemoLinks[make demo links] --> PortalWeb
  DemoLinks --> ArgoCD
  DemoLinks --> East
```

## Phase 1 Topology

| Cluster | Context | Docker network | Docker subnet |
| --- | --- | --- | --- |
| `mgmt` | `kind-mgmt` | `mesh-mgmt` | `10.201.0.0/16` |
| `east` | `kind-east` | `mesh-east` | `10.202.0.0/16` |
| `west` | `kind-west` | `mesh-west` | `10.203.0.0/16` |

Each cluster has one control-plane node and one worker node. MetalLB pools are
derived from the Docker subnet as `.255.200-.255.250` for each `/16` network.

## Phase 2 Runtime Git

| Component | Location | Notes |
| --- | --- | --- |
| Gitea | `mgmt`, namespace `mesh-git` | Pinned to `gitea/gitea:1.26.0`. |
| Runtime repo | `mesh/gitops` | Seeded from local `gitops/` on `make up`. |
| In-cluster URL | `http://gitea.local/mesh/gitops` | Resolved through `local/gitea` ExternalName service. |
| Demo CA manifests | `gitops/platform/certs/` | Root CA plus east/west Istio `cacerts` Secret YAML. |

## Phase 3 GitOps Control Plane

| Component | Location | Notes |
| --- | --- | --- |
| Argo CD | `mgmt`, namespace `argocd` | Pinned to `v3.3.7`. |
| Root app | `mesh-loop-root` | Syncs path `argocd` from `http://gitea.local/mesh/gitops`. |
| Workload clusters | `east`, `west` | Registered through Argo CD cluster Secrets. |
| Scene-zero children | none | ApplicationSets exist but generate no child Applications yet. |

## Phase 4 East Platform

| Component | Version | Install path |
| --- | --- | --- |
| Istio base / istiod / CNI / ztunnel | `1.29.2` | Upstream Istio Helm charts via Argo CD |
| cert-manager | `v1.20.2` | Jetstack Helm chart via Argo CD |
| kube-prometheus-stack | `84.0.1` | Prometheus community Helm chart via Argo CD |
| Kiali | `2.25.0` | Kiali server Helm chart via Argo CD |

## Phase 5 Multi-Cluster Ambient

| Component | Scope | Notes |
| --- | --- | --- |
| Gateway API CRDs | `east`, `west` | Vendored from Gateway API `v1.4.0` experimental install manifest. |
| Istio ambient platform | `east`, `west` | `meshID=mesh-loop`, per-cluster `global.network`, and `AMBIENT_ENABLE_MULTI_NETWORK=true`. |
| East-west Gateway | `east`, `west` | Gateway API `Gateway` named `istio-eastwestgateway`, HBONE listener on `15008`. |
| Istio PodMonitors | `east`, `west` | Prometheus scrapes `ztunnel`, `istiod`, and waypoint metrics so Kiali can render ambient TCP and pricing L7 graph traffic. |
| Remote secrets | reciprocal | Demo-only kubeconfigs generated from local workload-cluster credentials and reconciled by Argo CD. Istio receives `istio-remote-secret-*`; Kiali receives labeled audit secrets plus `kiali-multi-cluster-secret` for the direct chart mount. |

## Phase 6 Sample Apps

| App | Clusters | Exposure | Notes |
| --- | --- | --- | --- |
| `checkout` | `east` | `LoadBalancer` on port `8080` | `/whoami` reports cluster and pod; `/checkout` calls pricing and inventory. |
| `pricing` | `east`, `west` | ClusterIP on port `8080` | Provides `/whoami` and `/price`. |
| `inventory` | `east`, `west` | ClusterIP on port `8080` | Provides `/whoami` and `/stock`. |

The apps ApplicationSet watches `gitops/apps/*/*` and creates one Argo CD
Application per cluster/app pair, named `app-<cluster>-<app>`.

## Phase 7 Portal Backend

| Component | Location | Notes |
| --- | --- | --- |
| FastAPI backend | `mgmt`, namespace `portal` | Image `mesh-loop/portal-api:0.1.0`, service `portal-api`. |
| SQLite DB | `portal-api-data` PVC | Stores onboarded apps and access request metadata. |
| Gitea token | `portal/portal-gitea-token` Secret | Demo-only PAT generated by bootstrap, not stored in Git. |
| Git writes | `gitops/apps/<cluster>/<name>/app.yaml` | Generated Namespace, Deployment, and Service manifests. |

## Phase 8 Portal Frontend

| Component | Location | Notes |
| --- | --- | --- |
| React SPA | `mgmt`, namespace `portal` | Image `mesh-loop/portal-web:0.1.0`, service `portal-web`. |
| Screens | Apps, Access Requests, Catalog | Persona switcher sends `X-Persona` on API calls. |
| API access | Nginx `/api/*` proxy | Avoids CORS and keeps browser traffic local to the portal service. |
| Status polling | `GET /apps/{id}/status` | Portal API reads Argo CD Application status with scoped RBAC. |
| Grant display | Catalog app detail | Shows active approved grants, callee-side revoke, and opens the request form for that app. |

## Phase 9 Access Requests

| Component | Location | Notes |
| --- | --- | --- |
| Request store | SQLite `access_requests` table | Tracks PENDING, APPROVED, DENIED, and REVOKED requests. |
| Policy Git writes | `gitops/mesh-policies/<callee-cluster>/<callee-app>/from-<caller>.yaml` | Approval writes waypoint-scoped and ztunnel Istio `AuthorizationPolicy` resources; revocation deletes them. |
| Baseline deny | `gitops/mesh-policies/*/pricing/00-default-deny.yaml` and `02-waypoint-default-deny.yaml` | ztunnel admits only the pricing waypoint to pricing pods, and the waypoint denies unmatched callers to the `pricing` Service. |
| ApplicationSet | `mesh-loop-policies` | Watches `mesh-policies/*/*`, syncs every 10s, and prunes removed grants. |
| Demo | `make demo-zero-trust` | Proves deny-before-approval, approval, deny-without-Git-change, and revoke. |

Generated pricing grants enforce source identity at the Service waypoint and
enforce the caller plus port in a selector-based ztunnel companion policy. The
split matters for east-west ambient traffic: the remote HBONE gateway path does
not reliably expose the backend port to waypoint-layer RBAC, while ztunnel still
enforces port `8080` at the workload layer. The requested path is stored as a
policy annotation for auditability.

## Phase 10 Failover and Traffic Shifts

| Component | Location | Notes |
| --- | --- | --- |
| Failover demo | `demos/failover.sh` | Creates east/west checkout-to-pricing grants via the portal API, runs calls from a fresh debug pod in `east/checkout`, commits east `pricing` to zero replicas in runtime Git, and requires at least 99% successful post-scale calls from west. |
| Traffic-shift demo | `demos/traffic-shift.sh` | Commits `90-traffic-shift.yaml` into runtime Gitea under `mesh-policies/<cluster>/pricing/`, waits for waypoint-backed HTTPRoute acceptance, and samples live checkout-to-pricing traffic for the requested east/west split. |
| Dashboard GitOps | `gitops/platform/<cluster>/observability/phase10-dashboards.yaml` | Provides Grafana dashboards for cross-cluster traffic, zero-trust denials, and access grants. |

The failover path is the Phase 10 availability signal. The traffic-shift targets
install Gateway API `HTTPRoute` presets and an audit ConfigMap through GitOps.
Pricing is enrolled to an ambient waypoint in both workload clusters, and the
route weights select the global `pricing-east` and `pricing-west` backend
Services.

## Phase 11 Executive Lifecycle

| Component | Location | Notes |
| --- | --- | --- |
| Mgmt ingress | `gitops/argocd/ingress-nginx.yaml`; kind `extraPortMappings` 80/443 on `mgmt-control-plane` | Publishes the four demo URLs on host port 80. There is no `kubectl port-forward` in the demo path. See ADR 0006. |
| Cross-cluster bridge | `gitops/platform/mgmt/ingress-routes/` | `Service` + manually-managed `Endpoints` in the `ingress-bridges` namespace point at static MetalLB IPs (`10.202.255.210` for Kiali, `10.202.255.211` for Grafana) on east. ArgoCD's default `Endpoints`/`EndpointSlice` exclusion is removed in `40-argocd.sh`. |
| Continuous traffic | `gitops/platform/east/traffic-gen/` | Small `curlimages/curl` Deployment loops `GET /checkout` so Kiali shows live edges from the moment the demo opens. |
| Demo link manager | `infra/bootstrap/demo-links.sh` | Manages `/etc/hosts` aliases and waits for the four ingress URLs to answer. Sudo is only required for the one-time `/etc/hosts` step (`make demo-hosts`). |
| Demo wrapper | `infra/bootstrap/demo.sh` | Runs `doctor`, reconciles `make up`, blocks until URLs are reachable, then prints credentials via `creds.sh`. |
| Credentials | `infra/bootstrap/creds.sh` (`make creds`) | Re-prints URLs, the Kiali graph deep link, the Grafana dashboard deep link, and the Argo CD admin password. Idempotent, safe to run any time. |
| Status | `infra/bootstrap/status.sh` (`make status`) | One-screen health summary: Argo CD app counts, ambient namespaces per cluster, east-west gateway state, portal DB rows, URL reachability, traffic-gen rate. `VERBOSE=1` prints the full kubectl-get dump. |
| Reset script | `infra/bootstrap/reset-demo.sh` | Re-seeds runtime Gitea from local `gitops/`, clears/reseeds the portal DB, refreshes Argo CD, and verifies scene-zero apps, policies, traffic-gen, and the ingress stack. |
| Lifecycle cleanup | `pause`, `resume`, `down`, `nuke` | Stop/restart Kind containers around sleep cycles; remove demo host aliases, images, and Docker networks on teardown. |

## Phase 14/15 Token Authorization

| Component | Location | Notes |
| --- | --- | --- |
| Token issuer | `apps/token-issuer`, `gitops/apps/<cluster>/authz-system/` | Publishes JWKS and mints deterministic user and GitHub Actions-like JWT fixtures. |
| End-user JWT demo | `demos/jwt-scope.sh` | Commits ingress, pricing, and inventory JWT policies to runtime Gitea and validates positive and negative scope/propagation cases. |
| Machine-token demo | `demos/job-token.sh` | Commits GitHub Actions-like OIDC policies and validates repository owner, repository, ref, environment, audience, and machine scope claims. |
| Authorization docs | `docs/authorization-roadmap.md`, `docs/decisions/0007-token-authorization-layers.md` | Defines the service mesh vs API gateway capability map and the production token-exchange hardening note. |
