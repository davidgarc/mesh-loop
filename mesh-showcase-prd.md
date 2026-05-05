# PRD: Multi-Cluster Istio Ambient Showcase Platform

**Project name:** `mesh-loop`
**Owner:** David, Principal Architect, Infrastructure Architecture & Engineering
**Audience for artifact:** Tech executives
**Audience for build:** A coding agent (e.g., Claude Code) working phase-by-phase
**Status:** Draft v1 — ready for coding agent

---

## 1. Executive summary

A fully local, laptop-runnable showcase that demonstrates the **art of the possible** with a modern service mesh: Istio ambient mode, federated across multiple Kubernetes clusters, bootstrapped end-to-end via GitOps, with a self-service portal that lets application teams onboard into the mesh and broker app-to-app access through an approval flow. Once approved, the portal commits the right Istio/Kubernetes configuration to Git and ArgoCD reconciles it — zero manual `kubectl`.

The demo tells a crisp story in ~15 minutes: **"This is what a mesh-native platform buys you — secure-by-default service-to-service comms, self-service onboarding with owner-approved access, location-transparent service discovery, and automatic cross-cluster failover — and it all runs from a single `make up`."**

---

## 2. Goals and non-goals

### 2.1 Goals

1. **Execs can see value in 15 minutes.** The demo must make the platform-engineering value proposition viscerally obvious without a slide deck.
2. **Fully local.** `make up` on a reasonably-spec'd laptop (16 GB RAM minimum, 32 GB recommended) produces a working, multi-cluster, mesh-federated, GitOps-managed environment with no cloud dependencies.
3. **GitOps-native.** Every piece of runtime state is declared in Git. No imperative `kubectl apply` in the happy path. ArgoCD is the only thing talking to the clusters.
4. **Zero-trust by default.** New apps in the mesh cannot talk to other apps until access is explicitly granted through the portal.
5. **Owner-approved access.** The portal models *owners* per app, and access from A→B requires B's owner to approve before any `AuthorizationPolicy` lands in Git.
6. **Realistic multi-cluster patterns.** Show cross-cluster service discovery via global names, weighted traffic shifting, and automatic failover — patterns that justify a mesh over point-to-point networking.
7. **Ambient, not sidecars.** Use Istio ambient mode end-to-end. Sidecars are the *old* story; ambient is the *current* story.
8. **Handoff-ready.** A coding agent should be able to build this from this PRD without further clarification.

### 2.2 Non-goals

- **Not a production platform.** No HA control plane, no backup/restore, no SSO, no RBAC model beyond a simple `owner` field.
- **Not Wells Fargo-branded.** This is an architecture showcase; branding is out of scope for the initial build (can be added later).
- **No external cloud.** Nothing runs in AWS/Azure/GCP; no managed DNS, no cloud LB. Kind + MetalLB only.
- **No custom data plane.** Off-the-shelf Istio ambient (ztunnel + waypoint). No eBPF or Cilium variants.
- **No agent/AI integration in v1.** The GenAI layer is explicitly deferred — this PRD stays focused on the mesh story. (Can be a follow-on showcase.)

---

## 3. Demo narrative (the story we're telling execs)

The single guiding narrative the build must serve. All features exist to make this narrative land.

> **Scene 1 — "One command, whole platform."**
> `make up` runs. Three Kind clusters come up. ArgoCD bootstraps itself on the management cluster. A Git server (Gitea) comes up locally. ArgoCD reads the root "app of apps" from Git, and within 3–4 minutes the workload clusters have Istio ambient installed, east-west gateways wired, shared trust established, and observability running. The exec sees an ArgoCD dashboard going all-green. *No scripts ran against the workload clusters — everything came from Git.*
>
> **Scene 2 — "Self-service onboarding."**
> Presenter opens the portal. Clicks *"Onboard App."* Fills out: name (`checkout`), owner (`team-commerce@acme`), namespace (`checkout`), cluster (`east`). Submits. The portal writes a PR-equivalent commit to Git. ArgoCD syncs. The namespace is created, labeled ambient, and the sample app is deployed. *In under a minute.*
>
> **Scene 3 — "Secure by default."**
> A second app (`pricing`, in cluster `west`) is already onboarded. Presenter shows, live in Kiali, that `checkout` *cannot* call `pricing` — the call is denied at the ztunnel. "Zero trust isn't a slogan; it's the default."
>
> **Scene 4 — "Brokered access."**
> Presenter goes back to the portal, clicks *"Request access"* on the `checkout` page: "I need to call `pricing` on port 8080." Submits. Switches personas to the `pricing` owner. Sees the pending request, clicks *Approve*. Behind the scenes: portal generates a tight `AuthorizationPolicy` scoped to this caller→callee pair, commits to Git, ArgoCD reconciles. 20 seconds later, the call works. Kiali now shows the green edge.
>
> **Scene 5 — "Service discovery doesn't care where things live."**
> The app calls the canonical mesh service name `pricing.pricing.svc.cluster.local` (or an optional vanity alias such as `pricing.commerce.mesh.global` if implemented). That same name resolves whether `pricing` runs in `east`, `west`, or both. Presenter `kubectl delete`s the `pricing` pods in `west`. Within seconds traffic has re-steered to `east` with no caller code change and no DNS flip.
>
> **Scene 6 — "Traffic is a control plane, not a config file."**
> Presenter applies waypoint-backed `HTTPRoute` presets weighting `pricing` 90/10 east/west, then 50/50, then 0/100. The Grafana traffic panel tracks it in real time. "This is how blue/green, canary, region migration, and failover all become the *same* primitive."

Every feature in this PRD must map back to one of these scenes. If it doesn't, cut it.

---

## 4. Target architecture

### 4.1 Cluster topology

Three Kind clusters, each on its own Docker network (so we can exercise the multi-*network* multicluster story that went Beta in Istio 1.29):

| Cluster | Role | Kind network | Istiod | Workloads | East-west GW |
|---|---|---|---|---|---|
| `mgmt` | Control cluster: ArgoCD, Gitea, the portal, Kiali, Prometheus, Grafana | `mesh-mgmt` | no | platform only | no |
| `east` | Mesh member | `mesh-east` | yes | apps | yes |
| `west` | Mesh member | `mesh-west` | yes | apps | yes |

- **Topology model:** *Multi-primary, multi-network ambient.* Each workload cluster has its own `istiod`. They share a root CA (intermediate certs issued per-cluster by cert-manager). East-west gateways on `east` and `west` are the cross-cluster data path.
- **Why multi-primary, not primary-remote:** resilience narrative — `east` keeps working if `mgmt` goes away. Plays better in the exec story.
- **Why three clusters, not two:** separating the management plane from the workload planes is a pattern execs recognize, and it mirrors how David's real environment is shaped.

### 4.2 Networking

- **MetalLB** on each cluster, with a non-overlapping address pool from each Docker network's subnet, to give `Service type=LoadBalancer` real IPs (required for east-west gateways). Configuration discovered automatically by the bootstrap script.
- **Cross-cluster pod-to-pod is not required** — all cross-cluster traffic goes through east-west gateways, which is how ambient multi-network multicluster works.
- **Global service names:** the acceptance path uses Kubernetes service sameness with the canonical `pricing.pricing.svc.cluster.local` name across clusters. A friendlier `*.mesh.global` vanity alias can be added with `ServiceEntry`/DNS capture, but it is optional for v1 and must not be confused with L7 traffic shifting. Name resolution can work with ztunnel-only ambient; FR-6 traffic shifting requires the waypoint requirements in §4.8.

### 4.3 Identity and trust

- **cert-manager** deployed by ArgoCD on each workload cluster.
- A single **root CA** is generated once during bootstrap and stored as a `Secret` in the Gitea repo (sealed for realism, not for security — this is local only). Each cluster's `istiod` receives an intermediate issued from it. This gives all clusters a common SPIFFE trust domain (`mesh.local`).

### 4.4 GitOps

- **Two Git locations, different jobs:**
  - **GitHub** is the project's source of truth — source code, manifests, docs, PRD. This is what contributors clone and PR against.
  - **Gitea** is a throwaway Git server that runs as a container on `mgmt` *inside the demo*. It exists so ArgoCD and the portal have something local to read from / commit to without reaching out to the internet.
- **Bootstrap flow:** at `make up`, the bootstrap scripts stand up Gitea and push a copy of the repo's `gitops/` tree into it. From that point on, ArgoCD and the portal talk **only** to Gitea. The GitHub repo is never a runtime dependency and never receives portal-generated commits. `make down` destroys Gitea and all the demo commits along with it.
- **Portal abstraction:** the portal's Git integration goes through a `GitClient` interface. `GiteaClient` is the v1 implementation; swapping it for `GitHubClient` or `GitLabClient` is trivial and is what you'd do to take this pattern to a real environment.
- **ArgoCD** on `mgmt` with cluster credentials for `east` and `west` registered at bootstrap.
- **Root "app of apps"** in `gitops/argocd/root.yaml` that points to:
  - `platform/*` ApplicationSet → deploys Istio ambient, cert-manager, east-west gateway, observability to each workload cluster.
  - `apps/*` ApplicationSet → deploys sample apps per cluster based on folder structure.
  - `mesh-policies/*` Application → deploys generated `AuthorizationPolicy` and `ServiceEntry` resources produced by the portal.
- **Portal writes to Git via the Gitea HTTP API** (token auth), not via raw shell. All portal-created files live under `gitops/mesh-policies/<cluster>/<app>/` and `gitops/apps/<cluster>/<app>/`.

### 4.5 Observability

- Prometheus + Grafana with the Istio ambient dashboards.
- Kiali for the topology graph (most important visual for the exec demo — it *shows* zero-trust denial and it *shows* cross-cluster edges).
- Tempo (or Jaeger) for traces; low priority for v1, can be stubbed.

### 4.6 Sample apps

Three tiny Go apps (keep images <30 MB each):

- **`checkout`** — simulates an order placement; calls `pricing` and `inventory`.
- **`pricing`** — returns a price for a SKU.
- **`inventory`** — returns stock levels for a SKU.

Each app exposes a `/whoami` endpoint that reports its cluster and pod name so the exec can *see* where traffic landed.

### 4.7 Portal

- **Frontend:** React + Vite + Tailwind + shadcn/ui. Single-page, three screens: *Apps*, *Access Requests*, *Catalog*.
- **Backend:** FastAPI (Python 3.12). SQLite for metadata; sits behind a single pod in `mgmt`.
- **Git integration:** commits via Gitea HTTP API using a service account PAT stored as a Kubernetes Secret.
- **Persona switcher:** top-right dropdown simulates "acting as team X" — keeps the demo crisp without real auth.
- **No auth in v1.** `X-Persona` header drives who you are.

### 4.8 Waypoints and L7 traffic management

The demo must be explicit about the ambient data-plane boundary:

- **ztunnel-only is L4.** ztunnel provides the ambient secure overlay: mTLS, workload identity, L4 authorization, L4 telemetry, DNS capture/global service discovery, and TCP forwarding. ztunnel must not be presented as the component that enforces HTTP path/header matching, HTTPRoute weights, retries, timeouts, outlier-detection behavior, L7 authorization, or HTTP request metrics.
- **Traffic shifting is waypoint-backed.** Any demo feature that shifts HTTP traffic between `east` and `west`, or relies on HTTP-level telemetry, must route through an Istio ambient waypoint. A ztunnel-only ambient namespace is not sufficient for the Scene 6 weighted traffic-shift requirement.
- **`pricing` is the required v1 waypoint service.** In both `east` and `west`, the `pricing` namespace must contain an identically named `Gateway` called `pricing-waypoint`, with `gatewayClassName: istio-waypoint`, `istio.io/waypoint-for: service`, and an HBONE listener on port `15008`.
- **Services must be enrolled.** The canonical `Service/pricing` and the traffic-shift backend services `Service/pricing-east` and `Service/pricing-west` must be labeled `istio.io/use-waypoint: pricing-waypoint` in both clusters. The waypoint service generated by Istio must be marked global (`istio.io/global: "true"`) so cross-cluster waypoint routing works consistently.
- **Waypoint definitions must be synchronized.** Ambient multicluster assumes consistent waypoint names and configuration across clusters. ArgoCD must reconcile the `pricing-waypoint` resources and service-enrollment labels to both workload clusters from Git; demo scripts may verify readiness but must not be the source of truth.
- **Traffic-shift route shape.** The `demo-shift-*` presets must reconcile a Gateway API `HTTPRoute` attached to the canonical `pricing` Service (`parentRefs.kind: Service`, `parentRefs.name: pricing`) with weighted `backendRefs` for the cluster-specific backends (`pricing-east`, `pricing-west`). The route is accepted and enforced by the `pricing-waypoint`; it is not enforced by ztunnel.
- **Fail-fast verification.** The traffic-shift and failover scripts must fail before reporting success if the waypoint is missing, the services are not enrolled to the waypoint, the waypoint is not `Programmed`, the `HTTPRoute` is not accepted by the `pricing` Service parent, or sampled `/whoami` responses do not show the expected east/west split within tolerance.

---

## 5. Functional requirements

### FR-1 — Demo lifecycle UX

The project must treat stand-up and tear-down as a first-class demo concern, not an afterthought. The following `make` targets are required, each with deterministic, idempotent behavior:

| Target | Purpose | Expected duration |
|---|---|---|
| `make doctor` | Pre-flight: Docker running, ≥ 12 GB RAM free, required ports free (80/443/8080/3000/9090/20080 for Gitea/ArgoCD/etc.), Kind ≥ 0.24, kubectl, helm, istioctl, `uv`, Node ≥ 20. Prints a green/red table and exits non-zero if anything's missing. | < 5 s |
| `make up` | Full bring-up: clusters, MetalLB, Gitea, ArgoCD, cluster registration, root app-of-apps. Waits until ArgoCD reports all-green. Safe to re-run (idempotent). | < 7 min cold, < 2 min warm |
| `make demo` | Opinionated one-shot for exec demos. Calls `doctor`, then `up`, then pre-pulls demo app images, warms `/whoami` caches, adds `/etc/hosts` entries for `kiali.mesh.local` / `grafana.mesh.local` / `portal.mesh.local` / `argocd.mesh.local`, opens those four tabs in the default browser, and prints the scene-by-scene cheat sheet from `docs/demo-script.md`. | `up` + ~30 s |
| `make status` | Prints ArgoCD app states, ambient-namespace count per cluster, east-west gateway health, portal DB row counts. | < 5 s |
| `make pause` | Stops the three Kind node containers (`docker stop`) without deleting them. Preserves all state — ArgoCD, Gitea commits, portal DB. Use between demos on the same day. | < 10 s |
| `make resume` | Restarts paused Kind containers, waits for ArgoCD to re-sync, re-adds `/etc/hosts` entries. | < 90 s |
| `make reset-demo` | Keeps clusters up, but wipes the portal SQLite DB and resets `gitops/apps/` + `gitops/mesh-policies/` to scene-zero in Gitea. ArgoCD reconciles back to baseline. Use to re-run the full narrative without recreating clusters. | < 60 s |
| `make down` | Destroys all three Kind clusters, removes Docker networks, removes the `/etc/hosts` entries added by `make demo`. Local Docker image cache is preserved for faster next `make up`. | < 30 s |
| `make nuke` | `down` + prunes Docker volumes and the demo's Docker networks + removes the `mesh-loop/*` local images. For when something is wedged and you want a truly clean slate. | < 60 s |

Additional requirements:

- **Idempotency:** every target above must be safe to run twice in a row. No "already exists" failures.
- **Atomic logging:** each target writes to `.logs/<target>-<timestamp>.log` so a failed demo run can be diagnosed after the fact.
- **No manual cleanup:** after `make down`, `docker ps` and `docker network ls` show no mesh-loop artifacts. After `make nuke`, `docker images | grep mesh-loop` is empty.
- **Rollback-safe:** a Ctrl-C mid-`make up` leaves the environment recoverable by either `make up` (to resume) or `make down` (to wipe).

### FR-2 — App onboarding (portal)

- Form fields: `name`, `owner` (email/team), `namespace`, `cluster` (enum: `east` | `west`), `image`, `port`, `replicas`.
- On submit, portal generates a `Deployment`, `Service`, `Namespace` (ambient-labeled), and commits them to `gitops/apps/<cluster>/<name>/`.
- Returns a PR-style diff view to the user showing exactly what was committed.
- Within 60s of submit, ArgoCD has synced and the app is running. Portal polls and shows sync status.

### FR-3 — Catalog view

- Lists all onboarded apps across all clusters with owner, cluster, status (synced/degraded/pending), and recently-requested-access count.
- Clicking an app shows its endpoints, current `AuthorizationPolicy` grants (who can call it), and its topology in Kiali (deep link).

### FR-4 — Access request flow

- From any app page, "Request access to another app" opens a form: choose callee app (autocomplete from catalog), choose port/path, free-text justification.
- Submit creates an `AccessRequest` row in SQLite with status `PENDING`. No Git change yet.
- Callee owner sees the request in their *Requests* inbox. Actions: `Approve` | `Deny` with a comment.
- On `Approve`: portal generates the `AuthorizationPolicy` (and, if cross-cluster, any required `ServiceEntry`/global-name config), commits to `gitops/mesh-policies/<callee-cluster>/<callee-app>/from-<caller-app>.yaml`, and transitions the request to `APPROVED`.
- On `Deny`: no Git change; status becomes `DENIED`, caller sees the deny reason.
- Revocation: from the callee app's page, owner can revoke a grant. Portal removes the file from Git.

### FR-5 — Global service discovery demo

- Out of the box, `pricing` runs in `east` and `west`. Both are registered under the *same* canonical hostname `pricing.pricing.svc.cluster.local` from the mesh's perspective via the ambient multi-network machinery. A `pricing.commerce.mesh.global` alias is optional, but not required for v1 acceptance.
- Demo script: from a debug pod in `checkout` on `east`, hit `pricing` N times; show responses coming from both clusters by pod ID.
- Scripted `make demo-failover`: scales `pricing` in `east` to zero; subsequent calls all come from `west` within the outlier-detection window.
- Any tuned failover behavior that uses outlier detection, locality failover, or HTTP-aware load balancing must be enforced by the `pricing-waypoint` described in §4.8. Basic ztunnel L4 connectivity is enough to prove secure cross-cluster reachability, but it is not enough to satisfy the deterministic failover/traffic-management demo.

### FR-6 — Traffic shifting demo

- `make demo-shift-90-10`, `make demo-shift-50-50`, `make demo-shift-0-100` apply waypoint-backed preset `HTTPRoute` weights between the east and west `pricing` backends.
- These presets must be waypoint-backed. The acceptance condition is not merely that an `HTTPRoute` object exists; it must be `Accepted=True` for the `pricing` Service parent in both workload clusters, and live calls from `checkout` must show the requested east/west distribution within a documented tolerance.
- The route implementation must use the canonical `pricing` Service as the parent and the cluster-specific `pricing-east` / `pricing-west` Services as weighted backends. If another backend naming pattern is chosen, the PRD must be updated before implementation so the demo story remains reviewable.
- A ztunnel-only implementation of FR-6 is explicitly out of scope because ztunnel does not perform HTTP routing or weighted L7 traffic management.
- Grafana dashboard included in `gitops/platform/observability/dashboards/` visualizes request share per cluster per second.

### FR-7 — Observability

- Kiali reachable from `http://kiali.mesh.local` (via a `/etc/hosts` entry or mkcert + local DNS — keep it simple).
- Grafana reachable from `http://grafana.mesh.local`.
- Pre-provisioned dashboards: "Cross-cluster traffic," "Zero-trust denials," "Access grants over time (from portal DB)."

### FR-8 — Reset and replay

- `make reset-demo` wipes the portal DB, the `gitops/apps/` and `gitops/mesh-policies/` trees, re-pushes a clean baseline, and lets ArgoCD reconcile back to scene-zero. Lets you run the demo twice in a row without recreating clusters.

---

## 6. Non-functional requirements

- **Footprint:** full stack < 10 GB RAM resident, < 4 CPU cores sustained. Agent must tune `istiod`, Prometheus retention, and Grafana to fit.
- **Bring-up time:** `make up` to all-green ArgoCD in under **7 minutes** on a M2/Ryzen-class laptop. Bootstrap script parallelizes cluster creation.
- **Deterministic:** same `make up` run twice produces byte-identical Git state modulo timestamps and generated certs.
- **Offline-capable:** after images are pulled once, the demo works with Wi-Fi off.
- **No proprietary deps.** Everything MIT/Apache/BSD. No Solo.io Enterprise, no Tetrate. Upstream Istio only.
- **Docs:** a top-level `README.md` that a colleague can follow cold, and a `docs/demo-script.md` with the exec walkthrough, including verbatim talking points per scene.

---

## 7. Tech stack (prescriptive)

| Layer | Choice | Version target | Notes |
|---|---|---|---|
| Cluster runtime | Kind | ≥ 0.24 | 1 control plane + 1 worker per cluster |
| Kubernetes | v1.31+ | | matches Istio 1.29 support matrix |
| Service mesh | Istio | **1.29.x** | ambient profile; multi-network multicluster Beta |
| GitOps | ArgoCD | v2.12+ | |
| Git server | Gitea | latest | single container on `mgmt` |
| LoadBalancer | MetalLB | latest | L2 mode |
| Certs | cert-manager | latest | plus a root CA managed by a small bootstrap job |
| Observability | kube-prometheus-stack + Kiali + Tempo | | Istio ambient dashboards included |
| Portal backend | FastAPI, Python 3.12, `uv` for deps | | SQLite via SQLAlchemy |
| Portal frontend | React 18, Vite, Tailwind, shadcn/ui, TanStack Query | | |
| Sample apps | Go 1.23 | | single static binary, distroless image |
| Build orchestration | `make` + bash | | no Taskfile / just / mage |
| CI (optional) | GitHub Actions smoke test that runs `make up && make smoke && make down` on a large runner | | |

### Rationale highlights (for reviewers, not for the agent)

- **Istio 1.29** gives us the beta multi-network multicluster ambient support and current telemetry fixes; older 1.2x releases would force single-network or sidecar workarounds and would undercut the "this is the modern path" story.
- **FastAPI** matches David's Lightspeed stack and keeps the portal backend readable.
- **Gitea over GitHub** keeps everything offline and keeps secrets out of a public remote.
- **`uv`** matches David's existing Python tooling habits.

---

## 8. Repository layout

```
mesh-loop/
├── Makefile                         # lifecycle: doctor, up, demo, status, pause, resume, reset-demo, down, nuke, demo-*
├── README.md                        # quickstart
├── docs/
│   ├── architecture.md              # diagrams (Mermaid), topology, flow
│   ├── demo-script.md               # exec walkthrough
│   ├── runbook.md                   # troubleshooting
│   └── decisions/                   # ADRs (multi-primary, Gitea, ambient, etc.)
├── infra/
│   ├── kind/
│   │   ├── mgmt.yaml                # kind cluster config
│   │   ├── east.yaml
│   │   └── west.yaml
│   ├── metallb/                     # per-cluster MetalLB configs generated at runtime
│   ├── gitea/
│   │   └── compose.yaml             # or a manifest on mgmt
│   ├── bootstrap/
│   │   ├── 00-kind.sh
│   │   ├── 10-metallb.sh
│   │   ├── 20-gitea.sh
│   │   ├── 30-root-ca.sh
│   │   ├── 40-argocd.sh
│   │   ├── 50-register-clusters.sh
│   │   └── 60-root-app.sh
│   └── lib/                         # shared bash helpers
├── gitops/                          # mirrored into Gitea at bootstrap time
│   ├── argocd/
│   │   ├── root-app.yaml            # app of apps
│   │   ├── projects.yaml
│   │   └── appsets/
│   │       ├── platform.yaml
│   │       ├── apps.yaml
│   │       └── mesh-policies.yaml
│   ├── platform/
│   │   ├── istio-base/              # istio-base + CRDs
│   │   ├── istiod/                  # per-cluster values
│   │   ├── ztunnel/
│   │   ├── cni/                     # istio-cni, ambient
│   │   ├── east-west-gateway/
│   │   ├── cert-manager/
│   │   └── observability/
│   ├── apps/                        # baseline: pricing and inventory on both clusters
│   │   ├── east/
│   │   └── west/
│   └── mesh-policies/               # portal-managed; empty at scene zero
│       ├── east/
│       └── west/
├── portal/
│   ├── api/                         # FastAPI
│   │   ├── pyproject.toml
│   │   ├── app/
│   │   │   ├── main.py
│   │   │   ├── models.py
│   │   │   ├── routers/
│   │   │   ├── gitea_client.py
│   │   │   ├── yaml_templates/
│   │   │   └── policies.py          # AuthorizationPolicy + ServiceEntry generation
│   │   └── tests/
│   ├── web/
│   │   ├── package.json
│   │   ├── src/
│   │   └── ...
│   └── Dockerfile                   # multi-stage; final image < 200 MB
├── apps/                            # source for the three demo apps
│   ├── checkout/
│   ├── pricing/
│   └── inventory/
├── demos/
│   ├── failover.sh
│   ├── traffic-shift.sh
│   ├── call-trace.sh                # shows /whoami results from checkout
│   └── zero-trust-deny.sh
└── tests/
    ├── smoke.sh                     # called by CI
    └── e2e/
```

---

## 9. Milestones (how the agent will work)

The agent should deliver in phases. Each phase has an **acceptance test** that must pass before moving on.

### Phase 0 — Repo scaffold
- Create repo structure above. Populate `Makefile` with all target names as no-op echoes, including the full lifecycle set from FR-1 (`doctor`, `up`, `demo`, `status`, `pause`, `resume`, `reset-demo`, `down`, `nuke`). Write stub `README.md`.
- **Acceptance:** `make help` lists all targets; `tree -L 2` matches the layout; each `make <target>` prints a "not implemented yet" banner and exits 0.

### Phase 1 — Kind + MetalLB
- Bootstrap scripts `00-kind.sh`, `10-metallb.sh`. Three clusters on three Docker networks. MetalLB pool auto-derived from Docker subnet.
- **Acceptance:** all three `kubectl --context kind-<name>` are live; a sample `Service type=LoadBalancer` gets an external IP on each cluster.

### Phase 2 — Gitea + root CA
- Gitea running on `mgmt` with a seeded `gitops` repo containing the initial tree committed from local `gitops/`. Root CA generated and stored as a `Secret` in the repo (yaml), with a job that creates per-cluster intermediates.
- **Acceptance:** `git clone http://gitea.local/mesh/gitops` from inside the `mgmt` cluster works; a test cert signed by an intermediate validates against the root.

### Phase 3 — ArgoCD + cluster registration
- ArgoCD installed on `mgmt`. `east` and `west` registered as managed clusters. Root "app of apps" applied.
- **Acceptance:** ArgoCD UI shows the root app synced; it has no children yet (platform ApplicationSets exist but target empty directories).

### Phase 4 — Platform via GitOps (single cluster first)
- Fill in `gitops/platform/*`. Install Istio ambient, cert-manager, observability on `east` only via ApplicationSet. Validate.
- **Acceptance:** namespace `istio-system` on `east` has `istiod`, `ztunnel`, `istio-cni` running; Kiali reachable; a test namespace labeled `istio.io/dataplane-mode=ambient` gets ztunnel-brokered mTLS between two pods.

### Phase 5 — Multi-cluster ambient
- Extend to `west`. Install east-west gateways on both. Configure remote secrets so each istiod trusts the other. Confirm ambient multi-network multicluster per Istio 1.29 docs.
- **Acceptance:** a client pod on `east` can reach a service that *only* exists on `west` via its in-cluster DNS name (the mesh transparently routes through east-west gateways). Kiali shows the cross-cluster edge.

### Phase 6 — Sample apps deployed via GitOps
- `pricing` and `inventory` running on both `east` and `west`. `checkout` only on `east`. `pricing` includes the waypoint prerequisites from §4.8 in both clusters.
- **Acceptance:** `checkout`'s `/whoami` endpoint is reachable via MetalLB IP; apps have ambient labels; Kiali sees them; `pricing-waypoint` is present, `Programmed`, globally discoverable, and `Service/pricing` is enrolled to it in both clusters.

### Phase 7 — Portal backend
- FastAPI app, SQLite, Gitea client, YAML templates, routers for `apps`, `access-requests`, `catalog`.
- **Acceptance:** `curl -XPOST /apps` with a sample payload commits a YAML to Gitea on the right branch/path; `GET /apps` lists it.

### Phase 8 — Portal frontend
- React SPA with three screens. Persona switcher.
- **Acceptance:** end-to-end manual test: onboard an app from the UI, confirm it appears running within 60 seconds.

### Phase 9 — Access-request flow
- End-to-end: submit request → inbox → approve → policy committed → ArgoCD syncs → traffic works. Plus: deny, revoke.
- **Acceptance:** `make demo-zero-trust` script that walks the full flow end-to-end without human intervention except for clicking `Approve`, and prints PASS/FAIL for each step.

### Phase 10 — Failover + traffic shifting demos
- `make demo-failover`, `make demo-shift-*` scripts. Grafana dashboards provisioned via GitOps.
- `make demo-shift-*` commits the waypoint-enforced `HTTPRoute` presets through runtime Git/Gitea and waits for ArgoCD to reconcile them to both workload clusters.
- **Acceptance:** failover script kills `pricing` on one cluster; `curl` loop from `checkout` keeps a ≥ 99% success rate during the transition. Each `demo-shift-*` target verifies `pricing-waypoint` readiness, `HTTPRoute` acceptance on `Service/pricing`, Grafana/Prometheus visibility for waypoint L7 request metrics, and sampled `/whoami` responses matching the requested east/west split within tolerance.

### Phase 11 — Polish for execs
- `make reset-demo` works. `make pause` / `make resume` preserve state across a laptop-sleep cycle. `make nuke` returns the host to a clean slate. `docs/demo-script.md` matches reality beat-for-beat. Kiali graph is visually clean (prune noisy pods into a dedicated namespace). Ingress hostnames in `/etc/hosts` managed automatically by `make demo` / `make down`.
- **Acceptance:** (a) David (or a stand-in) runs through `docs/demo-script.md` cold without touching anything not mentioned in it; every scene lands. (b) `make up && make demo && make reset-demo && make pause && sleep 60 && make resume` completes without manual intervention and ends in a fully working, scene-zero state. (c) `make nuke` followed by `docker system df` shows no mesh-loop artifacts.

### Phase 12 (optional) — CI smoke test
- GitHub Actions workflow on a large runner that does `make up && make smoke && make down` in under 15 minutes.

---

## 10. Risks and open questions

| Risk / question | Mitigation / owner |
|---|---|
| Ambient multi-network multicluster is Beta as of 1.29; edge cases exist (e.g., east-west GW endpoint bias mentioned in the 1.29 release notes). | Pin to a specific 1.29 patch release; capture known limitations in `docs/runbook.md`; where behavior is unstable, add retry loops in demo scripts. |
| Implementer assumes ztunnel can enforce east/west HTTPRoute weights. | §4.8 and FR-6 are authoritative: traffic shifting requires `pricing-waypoint`, synchronized waypoint config in both clusters, accepted `HTTPRoute` status, and sampled request distribution. |
| Kind + MetalLB + three Docker networks on a laptop can hit resource limits (inotify watchers, file descriptors, RAM). | `make doctor` target that checks host prerequisites and tunes where possible; document sysctl/ulimit requirements. |
| Gitea in a single container is a single point of failure for the whole demo. | Fine for a demo. Document restore-from-snapshot in the runbook. |
| `AuthorizationPolicy` drift: portal and manual edits could fight. | Portal owns `gitops/mesh-policies/**` exclusively; README states it; ArgoCD `SyncPolicy: prune=true` so manual changes disappear on next sync. |
| Cross-cluster failover timing is a function of outlier detection + DNS TTL; visually unsatisfying if it takes 30s. | Tune `OutlierDetection` in the Istio config for fast convergence; confirm with measurement. |
| Exec attention span. | Demo script is **≤ 15 minutes**. Everything else is appendix. |
| Should we show sidecars at all? | **No.** Sidecars are intentionally not part of the story; a one-line mention in the architecture doc is enough. |

---

## 11. Success criteria (how we know we won)

1. Cold-start `make up` → all-green ArgoCD in < 7 minutes on a mid-range laptop, no manual intervention.
2. The full exec demo (Scenes 1–6) runs end-to-end in < 15 minutes from the portal and kubectl only, no YAML edits live.
3. A colleague who has never seen the repo can run the demo on their laptop using only `README.md` within 30 minutes.
4. At least three execs, after watching the demo, can correctly articulate *why* a mesh platform changes their cost/risk profile versus point-to-point app-to-app networking.

---

# Appendix A — Coding-agent prompt

The following block is the prompt to hand to the coding agent (Claude Code, Cursor agent, etc.). Paste this *along with* the full PRD above into the agent's initial context.

```
ROLE
You are a senior platform engineer building a local, self-contained demo that
showcases Istio ambient mode across multiple clusters, bootstrapped end-to-end
by GitOps (ArgoCD), with a self-service portal that brokers app-to-app access
via an owner-approval workflow.

CONTEXT
Read the attached PRD (mesh-showcase-prd.md) in full before writing any code.
Treat the PRD as authoritative. When it and your instincts disagree, ask — do
not silently diverge.

OPERATING PRINCIPLES
1. Work phase by phase, as defined in PRD §9 (Milestones). Do not start Phase
   N+1 until Phase N's acceptance test passes on a clean machine.
2. At the end of each phase, run the acceptance test and paste its output into
   the PR/commit description. If it fails, fix it before moving on.
3. Prefer upstream, open-source tooling. No proprietary or enterprise-tier
   components (no Solo.io GM, no Tetrate, no cloud services).
4. Everything is local. No AWS/Azure/GCP. No external DNS. No public Git.
5. Everything runtime-visible is in Git. Imperative kubectl is allowed only in
   `infra/bootstrap/*.sh` scripts during cluster bring-up, and only where
   GitOps cannot yet reach (ArgoCD install, cluster registration, initial
   secret seeding).
6. Every commit has a clear scope tied to a PRD section. Commit messages
   reference the phase and FR numbers (e.g., "phase-7: FR-2 onboarding API").
7. Idempotency is required. `make up` must be safe to re-run. Bootstrap
   scripts must detect existing state and skip or reconcile.
8. Pin versions. No `:latest` tags. Use Istio 1.29.x (whichever is the current
   patch), kube-prometheus-stack pinned, ArgoCD pinned.
9. Ambient only. Never install a sidecar. Never suggest sidecars as a
   workaround.
10. Multi-primary, multi-network. Each workload cluster has its own istiod.
11. L7 traffic management requires waypoints. FR-5 tuned failover and FR-6
   east/west traffic shifting must use the `pricing-waypoint` resources
   described in PRD §4.8; ztunnel-only ambient is not sufficient for
   HTTPRoute weights, HTTP metrics, or waypoint-scoped L7 policy.

CODING CONVENTIONS
- Python (portal/api): Python 3.12, `uv` for deps, `ruff` for lint+format,
  `pytest` for tests. Type hints everywhere. FastAPI + SQLAlchemy + Pydantic.
- TypeScript (portal/web): strict mode. React 18 + Vite + Tailwind + shadcn/ui
  + TanStack Query. No Redux. No class components.
- Go (apps/*): single module per app, distroless final image, < 30 MB.
- Bash (infra/*, demos/*): `set -euo pipefail`, `shellcheck`-clean.
- YAML: kustomize-style overlays where per-cluster variance is needed; plain
  manifests otherwise. Helm charts only via ArgoCD, never rendered ahead of
  time to disk.
- No secrets in Git that aren't clearly marked as demo-only. README must call
  this out.

DELIVERABLES PER PHASE
For each phase:
  a) All code/config for the phase.
  b) Updated Makefile targets.
  c) An acceptance-test script under tests/acceptance/phaseNN.sh that a human
     or CI can run to verify the phase independently.
  d) A short journal entry under docs/build-log/phaseNN.md describing what you
     did, what surprised you, and any deviations from the PRD (with
     justification).

DOCUMENTATION
- README.md kept current at every phase boundary. "Works today" is more
  important than "will work eventually."
- docs/architecture.md has at least one Mermaid diagram showing the three-
  cluster topology and the GitOps flow.
- docs/demo-script.md must match the PRD's Scene 1–6 narrative exactly, with
  verbatim talking points and the commands to run per scene.
- docs/decisions/ has one ADR per major choice (multi-primary vs primary-
  remote, Gitea vs GitHub, FastAPI vs Go, etc.).

ESCALATE (don't guess) WHEN
- Istio 1.29 ambient multi-network multicluster docs conflict with what you're
  observing in practice.
- A Kind/MetalLB/Docker combination breaks in a host-specific way.
- A decision would meaningfully change the demo narrative (§3 of the PRD).
- You are tempted to introduce a component not listed in §7 of the PRD.

DO NOT
- Add a GenAI/"AI assistant" feature. Out of scope for v1.
- Add authentication beyond the persona header. Out of scope for v1.
- Add sidecar-mode Istio anywhere.
- Implement traffic-shift or tuned failover demos with ztunnel-only ambient.
- Use `latest` tags.
- Introduce cloud dependencies.
- Break `make down && make up` determinism.

START
Begin with Phase 0 (repo scaffold). Propose the directory tree, the Makefile
target list, and the README outline for my review before writing code for
later phases.
```

---

# Appendix B — Quick reference for reviewers

- **Istio 1.29** (released Feb 2026) brought ambient multi-network multicluster support to **Beta**, including telemetry improvements and a Kiali guide for ambient multi-network. Single-network multicluster ambient is still Alpha as of this writing. Pin to the latest 1.29 patch.
- **Ambient GA** was Istio 1.24 (Nov 2024). Anything older than 1.28 has meaningful multi-cluster gaps.
- **ztunnel is L4-only.** HTTPRoute weighting, HTTP metrics, L7 policy, retries/timeouts, and tuned outlier-detection/failover behavior require waypoint proxies. For this PRD, `pricing-waypoint` is the required L7 enforcement point for east/west traffic shifting.
- **Ambient multicluster waypoint names must match.** Keep `pricing-waypoint` identically named and GitOps-synchronized in `east` and `west`; route acceptance and traffic distribution are part of the Phase 10 acceptance test.
- **Kind + MetalLB** is the accepted pattern for local `type=LoadBalancer` on Docker; verify each Docker network's subnet before allocating MetalLB pools to avoid collisions.
- **ArgoCD + Gitea** avoids any external Git dependency; the portal commits via Gitea's HTTP API. This is the only piece that would change materially when taking this pattern to a real environment (replace Gitea with GitHub Enterprise / Bitbucket / internal GitLab).
