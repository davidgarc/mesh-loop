# PRD: Multi-Cluster Istio Ambient Showcase Platform

**Project name:** `mesh-loop`
**Owner:** David, Principal Architect, Infrastructure Architecture & Engineering
**Audience for artifact:** Tech executives
**Audience for build:** A coding agent (e.g., Claude Code) working phase-by-phase
**Status:** v1 implemented through Phase 11; v2 authorization extension planning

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

> **Scene 7 — "Gateway-style authorization, inside the mesh."**
> Presenter calls `pricing` three ways from the same approved service path: no token, a valid JWT without `pricing:read`, and a valid JWT with `pricing:read`. The first two are denied at the waypoint; the third succeeds. Then a `job-runner` workload repeats the pattern with a machine token, followed by a `/premium/*` request delegated to OPA. "The gateway pattern was never just about where traffic enters. It was about consistently enforcing who, what token, what scope, and what policy. For internal APIs, the mesh can move that control point next to the service."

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

### 4.9 API-gateway-equivalent request authorization

The v2 authorization story extends the existing service-identity model with request-identity and policy-engine enforcement. The target narrative is not "a mesh replaces every API gateway everywhere." It is: **for east-west service calls, the mesh can enforce the same core request authorization controls that teams commonly associate with API gateways, while keeping service-to-service identity and L7 policy close to the workload.**

The demo will show four layers, each with a clear job:

1. **Workload identity and transport security — already implemented.** ztunnel enforces mTLS, SPIFFE workload identity, and L4 default-deny. This answers "which workload is calling which service?"
2. **Native JWT validation and scope authorization.** A waypoint-scoped `RequestAuthentication` validates JWT access tokens from a configured issuer/JWKS/audience. A waypoint-scoped `AuthorizationPolicy` then matches token claims such as `request.auth.claims[scope]`, `request.auth.claims[permission]`, `request.auth.audiences`, or `request.auth.principal` alongside the caller's SPIFFE principal, HTTP method, path, and host. This answers "does this request token allow this operation?"
3. **Machine/job token validation.** Any job token that is a JWT and has a discoverable or configured JWKS can use the same native path. The demo will use a local OIDC-style issuer to mint short-lived machine tokens for a `job-runner` workload. If a real enterprise token is opaque and requires introspection, the native Istio path is not enough; use external authorization.
4. **External policy decision point.** A waypoint-scoped `AuthorizationPolicy` with `action: CUSTOM` delegates selected requests to an Envoy `ext_authz` provider. The provider can be OPA/Rego, a custom CEL-like evaluator, `oauth2-proxy`, or a house-built authorization service. This answers "does enterprise policy allow this request after evaluating claims, headers, workload identity, app metadata, and contextual rules?"

Recommended demo posture:

- **Use native Istio first** for issuer, audience, expiration, signature, scope, method, path, and caller-service checks. These are fast, declarative, GitOps-friendly, and enough to mirror many API gateway OAuth scope policies.
- **Use external authorization second** for complex ABAC/ReBAC, centralized policy ownership, entitlement lookups, token introspection, consent/step-up checks, or policies that must be authored in Rego/CEL rather than in `AuthorizationPolicy`.
- **Keep a gateway in the architecture where it is still the right tool**: public north-south entry, OIDC browser login, API keys, developer portal, monetization, quotas/rate limits, request/response transformation, partner onboarding, and API lifecycle management. The mesh proposal is strongest for internal service-to-service APIs and internal job-to-service calls.
- **Fail closed.** Default-deny remains the baseline at ztunnel and waypoint. Request-token checks are positive-match allow rules, not broad negative-match deny rules.
- **Preserve defense in depth.** A request may need both a trusted workload principal and a valid token scope. A stolen token from the wrong workload should not be enough; a trusted workload without the required token should not be enough for endpoints marked token-protected.
- **Avoid raw EnvoyFilter as the main demo path.** Envoy supports advanced RBAC and CEL-style expressions, but the maintainable enterprise path is Istio APIs plus a named external authorizer. EnvoyFilter/Wasm can be mentioned as advanced escape hatches, not the proposed standard.

Example native scope policy shape for the future implementation:

```yaml
apiVersion: security.istio.io/v1
kind: RequestAuthentication
metadata:
  name: pricing-jwt
  namespace: pricing
spec:
  targetRefs:
    - group: ""
      kind: Service
      name: pricing
  jwtRules:
    - issuer: "https://issuer.mesh-loop.local"
      audiences: ["pricing.internal"]
      jwksUri: "http://mesh-token-issuer.authz-system.svc.cluster.local/.well-known/jwks.json"
---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: pricing-read-scope
  namespace: pricing
spec:
  targetRefs:
    - group: ""
      kind: Service
      name: pricing
  action: ALLOW
  rules:
    - from:
        - source:
            principals:
              - "mesh.local/ns/checkout/sa/default"
      to:
        - operation:
            methods: ["GET"]
            paths: ["/price", "/whoami"]
      when:
        - key: request.auth.claims[scope]
          values: ["pricing:read"]
```

Example external policy-engine shape:

```yaml
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: pricing-premium-external-authz
  namespace: pricing
spec:
  targetRefs:
    - group: ""
      kind: Service
      name: pricing
  action: CUSTOM
  provider:
    name: mesh-loop-opa
  rules:
    - to:
        - operation:
            paths: ["/premium/*"]
```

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

### FR-9 — End-user JWT/OAuth scope authorization demo

- The platform includes a local, demo-only OAuth/OIDC token issuer with JWKS discovery. It can mint short-lived end-user JWTs with claims such as `iss`, `sub`, `aud`, `scope` or `scp`, `groups`, `tenant`, `customer_id`, and `entitlements`.
- The public entry path is `client -> ingress gateway -> checkout`. The ingress gateway has `RequestAuthentication` and `AuthorizationPolicy` resources that validate issuer, audience, signature, expiry, and required edge scopes such as `checkout:order`.
- The ingress JWT rule keeps the original token for the upstream request so `checkout` can receive the bearer token. In Istio terms, this requires `forwardOriginalToken: true`; otherwise the token is not available to the application for downstream propagation.
- `checkout` forwards the original user bearer token when it calls downstream services such as `pricing` or `inventory`.
- Downstream services that need user-context authorization have waypoint-scoped `RequestAuthentication` and `AuthorizationPolicy` resources. For example, `pricing` can require both source principal `mesh.local/ns/checkout/sa/default` and scope `pricing:read` on `/price`.
- At least one downstream app performs simple application-level authorization using the same user token. Example: `inventory` validates the JWT or consumes carefully controlled verified claims and only returns customer-specific inventory when `tenant` and `customer_id` claims match the requested resource.
- The portal can generate a token-aware grant that combines workload principal, HTTP method/path, audience, and one or more required scopes.
- Phase 14 must follow Istio security best practices:
  - `RequestAuthentication` is never treated as sufficient by itself; every protected path also has an `AuthorizationPolicy` that positively requires a valid `requestPrincipal`, expected claims, method, and path.
  - Authorization policies use default-deny plus `ALLOW` rules with positive matching whenever practical.
  - Ambient L7 JWT/path/method checks are attached with `targetRefs` to the ingress `Gateway` or enrolled downstream `Service`; selector-based L7 policy is not used for waypoint enforcement.
  - The demo uses one token location, the `Authorization: Bearer` header, because Istio does not support multiple simultaneous token locations deterministically.
  - The application-level authorization check uses Option A: validate the original forwarded JWT against JWKS before trusting user claims. Do not use `outputClaimToHeaders` in the demo path. If a future variant uses claim headers, those headers must be treated as mesh-internal verified context only and must not be accepted from untrusted direct callers.
  - The demo forwards the original user token to make propagation visible. Token exchange at the mesh edge into a short-lived, limited-scope internal token is documented as production hardening, but is intentionally out of scope for the Phase 14 demo.
- Demo script `make demo-jwt-scope` proves:
  - no token at ingress -> denied;
  - invalid issuer/audience/signature -> denied;
  - valid token without required edge scope -> denied at ingress;
  - valid token with edge scope reaches `checkout`;
  - `checkout` downstream call without forwarding the token -> denied at the downstream waypoint;
  - forwarded valid token without downstream scope -> denied at the downstream waypoint;
  - forwarded valid token with downstream scope from approved `checkout` workload -> allowed;
  - forwarded valid token from an unapproved workload -> denied even if the scope is valid;
  - forwarded valid token passes mesh checks but fails app-level tenant/customer authorization -> app returns a domain-level 403.
- Kiali/Grafana or structured logs show the denial reason class: ingress missing/invalid JWT, missing scope, downstream source-principal mismatch, downstream missing scope, or app-level authorization denial.

### FR-10 — Job token authorization demo

- Add a fake external CI runner that simulates GitHub Actions calling an in-mesh service through the ingress gateway.
- The local token issuer includes a GitHub Actions-like OIDC mode. It publishes JWKS and mints signed JWTs with claims modeled after GitHub workflow identity: `iss`, `aud`, `sub`, `repository`, `repository_owner`, `repository_id`, `ref`, `workflow`, `job_workflow_ref`, `run_id`, `run_attempt`, `actor`, and `environment`.
- `make demo-job-token` proves that an external machine token can be validated at the gateway/waypoint L7 enforcement point and authorized by policy without adding token-parsing code to `pricing`.
- The positive case requires a token from the trusted fake GitHub Actions issuer, an expected audience, an approved `repository_owner`, an approved `repository`, an approved `ref` or `environment`, and the required API scope.
- Negative cases include wrong audience, wrong repository owner, wrong branch/environment, missing scope, expired token, and direct in-mesh call that tries to bypass the gateway-only external-job policy.
- The PRD must explicitly document the production decision point: JWT/OIDC job tokens with JWKS use `RequestAuthentication`; opaque job tokens or tokens needing online introspection use external authorization.

### FR-11 — External policy engine demo

- Deploy a GitOps-managed external authorizer in both workload clusters or in a shared reachable namespace. The default implementation is OPA using the Envoy external authorization API.
- Configure `istiod` mesh config with a named `extensionProviders` entry, for example `mesh-loop-opa`.
- Add a portal policy mode that writes `AuthorizationPolicy` resources with `action: CUSTOM` for selected routes.
- Policy input must include request method/path/headers, validated JWT claims where available, source SPIFFE principal, destination service, namespace, and app metadata where practical.
- `make demo-opa-authz` proves a Rego policy can allow and deny requests based on a combination of JWT scope, workload identity, path, and an app metadata rule.
- Add an ADR that compares OPA/Rego with a CEL-like custom authorizer. The recommended implementation path is OPA first, with CEL-like policy as a swappable provider behind the same `ext_authz` contract if the enterprise has a CEL policy standard.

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
| Token validation | Istio `RequestAuthentication` + `AuthorizationPolicy` | mesh version | waypoint-scoped JWT validation and claim/scope authorization |
| Policy engine | OPA external authorization | pinned image | v2 default for `ext_authz`; CEL-like authorizer evaluated as an optional provider |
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

### Phase 0 — Repo scaffold — **Completed**
- Create repo structure above. Populate `Makefile` with all target names as no-op echoes, including the full lifecycle set from FR-1 (`doctor`, `up`, `demo`, `status`, `pause`, `resume`, `reset-demo`, `down`, `nuke`). Write stub `README.md`.
- **Acceptance:** `make help` lists all targets; `tree -L 2` matches the layout; each `make <target>` prints a "not implemented yet" banner and exits 0.

### Phase 1 — Kind + MetalLB — **Completed**
- Bootstrap scripts `00-kind.sh`, `10-metallb.sh`. Three clusters on three Docker networks. MetalLB pool auto-derived from Docker subnet.
- **Acceptance:** all three `kubectl --context kind-<name>` are live; a sample `Service type=LoadBalancer` gets an external IP on each cluster.

### Phase 2 — Gitea + root CA — **Completed**
- Gitea running on `mgmt` with a seeded `gitops` repo containing the initial tree committed from local `gitops/`. Root CA generated and stored as a `Secret` in the repo (yaml), with a job that creates per-cluster intermediates.
- **Acceptance:** `git clone http://gitea.local/mesh/gitops` from inside the `mgmt` cluster works; a test cert signed by an intermediate validates against the root.

### Phase 3 — ArgoCD + cluster registration — **Completed**
- ArgoCD installed on `mgmt`. `east` and `west` registered as managed clusters. Root "app of apps" applied.
- **Acceptance:** ArgoCD UI shows the root app synced; it has no children yet (platform ApplicationSets exist but target empty directories).

### Phase 4 — Platform via GitOps (single cluster first) — **Completed**
- Fill in `gitops/platform/*`. Install Istio ambient, cert-manager, observability on `east` only via ApplicationSet. Validate.
- **Acceptance:** namespace `istio-system` on `east` has `istiod`, `ztunnel`, `istio-cni` running; Kiali reachable; a test namespace labeled `istio.io/dataplane-mode=ambient` gets ztunnel-brokered mTLS between two pods.

### Phase 5 — Multi-cluster ambient — **Completed**
- Extend to `west`. Install east-west gateways on both. Configure remote secrets so each istiod trusts the other. Confirm ambient multi-network multicluster per Istio 1.29 docs.
- **Acceptance:** a client pod on `east` can reach a service that *only* exists on `west` via its in-cluster DNS name (the mesh transparently routes through east-west gateways). Kiali shows the cross-cluster edge.

### Phase 6 — Sample apps deployed via GitOps — **Completed**
- `pricing` and `inventory` running on both `east` and `west`. `checkout` only on `east`. `pricing` includes the waypoint prerequisites from §4.8 in both clusters.
- **Acceptance:** `checkout`'s `/whoami` endpoint is reachable via MetalLB IP; apps have ambient labels; Kiali sees them; `pricing-waypoint` is present, `Programmed`, globally discoverable, and `Service/pricing` is enrolled to it in both clusters.

### Phase 7 — Portal backend — **Completed**
- FastAPI app, SQLite, Gitea client, YAML templates, routers for `apps`, `access-requests`, `catalog`.
- **Acceptance:** `curl -XPOST /apps` with a sample payload commits a YAML to Gitea on the right branch/path; `GET /apps` lists it.

### Phase 8 — Portal frontend — **Completed**
- React SPA with three screens. Persona switcher.
- **Acceptance:** end-to-end manual test: onboard an app from the UI, confirm it appears running within 60 seconds.

### Phase 9 — Access-request flow — **Completed**
- End-to-end: submit request → inbox → approve → policy committed → ArgoCD syncs → traffic works. Plus: deny, revoke.
- **Acceptance:** `make demo-zero-trust` script that walks the full flow end-to-end without human intervention except for clicking `Approve`, and prints PASS/FAIL for each step.

### Phase 10 — Failover + traffic shifting demos — **Completed**
- `make demo-failover`, `make demo-shift-*` scripts. Grafana dashboards provisioned via GitOps.
- `make demo-shift-*` commits the waypoint-enforced `HTTPRoute` presets through runtime Git/Gitea and waits for ArgoCD to reconcile them to both workload clusters.
- **Acceptance:** failover script kills `pricing` on one cluster; `curl` loop from `checkout` keeps a ≥ 99% success rate during the transition. Each `demo-shift-*` target verifies `pricing-waypoint` readiness, `HTTPRoute` acceptance on `Service/pricing`, Grafana/Prometheus visibility for waypoint L7 request metrics, and sampled `/whoami` responses matching the requested east/west split within tolerance.

### Phase 11 — Polish for execs — **Completed**
- `make reset-demo` works. `make pause` / `make resume` preserve state across a laptop-sleep cycle. `make nuke` returns the host to a clean slate. `docs/demo-script.md` matches reality beat-for-beat. Kiali graph is visually clean (prune noisy pods into a dedicated namespace). Ingress hostnames in `/etc/hosts` managed automatically by `make demo` / `make down`.
- **Acceptance:** (a) David (or a stand-in) runs through `docs/demo-script.md` cold without touching anything not mentioned in it; every scene lands. (b) `make up && make demo && make reset-demo && make pause && sleep 60 && make resume` completes without manual intervention and ends in a fully working, scene-zero state. (c) `make nuke` followed by `docker system df` shows no mesh-loop artifacts.

### Optional follow-up — CI smoke test
- GitHub Actions workflow on a large runner that does `make up && make smoke && make down` in under 15 minutes.

### Phase 12 — Authorization architecture baseline
- Add `docs/authorization-roadmap.md` that explains which API-gateway authorization capabilities are covered natively by Istio, which require an external authorizer, and which remain better suited to a gateway.
- Add `docs/decisions/0007-token-authorization-layers.md` with the selected layering model: ztunnel service identity, ingress JWT enforcement, waypoint JWT/scope checks, application-level domain authorization, external CI/CD OIDC federation, and optional external policy engine.
- The baseline must explicitly separate three identities:
  - external request identity from a JWT/OIDC token at ingress;
  - in-mesh workload identity from Istio mTLS/SPIFFE;
  - application resource identity such as tenant, customer, repository, branch, or environment claims.
- The roadmap must include two concrete end-to-end flows:
  - end-user OAuth/OIDC: `client -> ingress gateway -> checkout -> downstream waypoint -> inventory app authorization`;
  - external CI/CD OIDC: `fake GitHub Actions runner -> ingress gateway -> in-mesh service`.
- The roadmap must explicitly state the Phase 14 demo choice: forward and revalidate the original user JWT. Do not implement `outputClaimToHeaders` or token exchange in the demo path.
- The roadmap must document token exchange as a production hardening option, not a Phase 14 requirement.
- The roadmap must explicitly state the Phase 15 caller starts outside the mesh and therefore has no Istio source principal at ingress. Its initial request identity is the trusted OIDC JWT; once traffic is inside the mesh, normal workload identity and waypoint policy can still apply to subsequent service calls.
- The roadmap must identify which policies attach to ingress `Gateway` resources and which attach to waypoint-enrolled `Service` resources through `targetRefs`.
- The roadmap must also call out the ambient default-deny implication: an ingress `Gateway` L7 allow decision does not by itself grant backend reachability. Protected backend services still need explicit ztunnel L4 allowance from the ingress gateway service account, and any downstream L7 checks stay on the service waypoint.
- The roadmap must keep the enterprise boundary clear: API keys, quotas, public login, developer portals, and monetization remain API-management concerns unless a separate product capability is added; the mesh replacement story is about authenticated request enforcement for selected internal API paths.
- **Acceptance:** the docs include an operator-facing capability matrix covering mTLS identity, ingress JWT validation, downstream JWT validation, OAuth scope matching, user-token propagation, app-level tenant/customer authorization, GitHub Actions-like OIDC job tokens, opaque token introspection, OPA/Rego, CEL-like policy, rate limiting, API keys, and public OIDC login.

### Phase 13 — Local token issuer and tokenized clients
- Add a demo-only OAuth/OIDC token issuer service or script that publishes JWKS and mints signed JWTs for both Phase 14 end-user scenarios and Phase 15 fake GitHub Actions scenarios. This is a mock IdP for local repeatability, but the issuer/JWKS/audience contract must match the shape of a real IdP such as Keycloak, Entra ID, or GitHub OIDC.
- Deploy the mock issuer into `authz-system` in each workload cluster as a cluster-local service. Do not make it a global service; each cluster should resolve its local JWKS endpoint so Istio and application validators do not randomly fetch keys from the other cluster.
- Use deterministic demo key material so both local issuers publish the same public JWKS during repeatable demos. This is a demo-only convenience, not a production key-management recommendation; production should use a real IdP, rotation, and external key custody.
- The issuer supports at least two issuer profiles:
  - `mesh-loop-user-idp`: user tokens with `sub`, `aud`, `scope` or `scp`, `groups`, `tenant`, `customer_id`, `entitlements`, `iat`, `nbf`, and `exp`;
  - `mesh-loop-github-actions`: CI/CD OIDC tokens with GitHub Actions-like claims: `sub`, `aud`, `repository`, `repository_owner`, `repository_id`, `ref`, `workflow`, `job_workflow_ref`, `run_id`, `run_attempt`, `actor`, `environment`, `iat`, `nbf`, and `exp`.
- User-token audiences must cover each authorization layer used in Phase 14, including the ingress-facing checkout audience and downstream service audiences such as pricing and inventory. CI/CD tokens must use a distinct automation audience such as `mesh-loop-ci`.
- The issuer can mint deterministic positive and negative fixtures: valid token, expired token, not-yet-valid token, wrong issuer, wrong audience, wrong signature, missing edge scope, missing downstream scope, wrong tenant/customer, wrong repository owner, wrong repository, wrong branch/ref, wrong environment, and missing machine scope. Expired fixtures must be far enough in the past to remain denied even with normal JWT clock skew.
- Fixture names must map to the layer that should reject them: ingress JWT validation, ingress scope/claim policy, downstream waypoint JWT/scope policy, downstream source-principal binding, application resource authorization, or CI/CD OIDC claim policy.
- Extend demo clients so scripts can call the ingress gateway with no token, a selected user token, or a selected GitHub Actions-like token.
- Extend `checkout` so it can intentionally forward or drop the original user bearer token when calling downstream services. This supports the Phase 14 propagation tests.
- Add a token inspection helper for demo output that prints non-sensitive decoded claims and never logs private keys or full bearer tokens.
- **Acceptance:** token issuer JWKS is reachable from ingress and workload clusters through cluster-local service names; generated tokens validate against that JWKS in both mesh policy and application code; demo clients can inject selected tokens into the `Authorization` header; `checkout` can prove both forwarded-token and dropped-token downstream calls; fixture names map one-to-one to the Phase 14 and Phase 15 negative cases.

### Phase 14 — Native JWT and OAuth-scope enforcement
- Add GitOps manifests and portal templates for ingress-gateway and waypoint-scoped `RequestAuthentication` plus token-aware `AuthorizationPolicy` resources.
- Configure ingress `RequestAuthentication` with `forwardOriginalToken: true` for the end-user flow so `checkout` can propagate the bearer token to downstream services.
- Extend `checkout` so it can call downstream services with and without the original bearer token. This makes token propagation visible in the demo instead of implicit.
- Extend one downstream app, preferably `inventory`, with a deliberately small application-level authorization check against a user claim such as `tenant`, `customer_id`, or `entitlements`.
- Do not implement token exchange in Phase 14. Capture token exchange as production guidance in the Phase 12 authorization roadmap or ADR.
- Extend the access-request model with optional `required_scopes`, `audiences`, `methods`, `paths`, `token_mode`, and `propagate_user_token` fields.
- Add `make demo-jwt-scope`.
- **Acceptance:** `make demo-jwt-scope` proves the full FR-9 chain: ingress JWT enforcement, user token propagation through `checkout`, downstream waypoint JWT/scope enforcement, workload-principal binding, and app-level tenant/customer authorization.

### Phase 15 — Machine-to-machine and job-token enforcement
- Add a fake external GitHub Actions runner script/container and GitHub Actions-like OIDC token examples.
- Route the simulated external job through the local ingress gateway before it reaches `pricing`.
- Add portal/demo support for policy rules that match OIDC workflow claims such as `repository_owner`, `repository`, `ref`, `environment`, `job_workflow_ref`, `run_id`, `aud`, and `scope`.
- Add `make demo-job-token`.
- **Acceptance:** `make demo-job-token` proves the mesh can authorize a GitHub Actions-like external job call with a signed OIDC JWT and deny the same request when the token is absent, expired, wrong-audience, wrong-repository-owner, wrong-repository, wrong-branch/environment, or missing scope.

### Phase 16 — External policy engine
- Deploy OPA with the Envoy external authorization plugin, or a small custom external authorization service that can load Rego policies through OPA.
- Configure Istio `extensionProviders` through GitOps-managed Helm values and add `AuthorizationPolicy action: CUSTOM` templates.
- Add `make demo-opa-authz`.
- **Acceptance:** `make demo-opa-authz` proves external policy can deny `/premium/*` unless the request has the approved workload principal, valid JWT, required scope, and a metadata condition from policy data.

### Phase 17 — CEL-like policy option
- Add an ADR comparing three options: native Istio `AuthorizationPolicy` conditions, Envoy RBAC/CEL through low-level configuration, and a CEL-like external authorizer.
- If a CEL demo is worthwhile, implement it as a swappable `ext_authz` provider rather than raw `EnvoyFilter`.
- **Acceptance:** the ADR chooses whether the shipped demo remains OPA-only or includes `make demo-cel-authz`; either way, the PRD records the enterprise recommendation and why.

---

## 10. Risks and open questions

| Risk / question | Mitigation / owner |
|---|---|
| Ambient multi-network multicluster is Beta as of 1.29; edge cases exist (e.g., east-west GW endpoint bias mentioned in the 1.29 release notes). | Pin to a specific 1.29 patch release; capture known limitations in `docs/runbook.md`; where behavior is unstable, add retry loops in demo scripts. |
| Implementer assumes ztunnel can enforce east/west HTTPRoute weights. | §4.8 and FR-6 are authoritative: traffic shifting requires `pricing-waypoint`, synchronized waypoint config in both clusters, accepted `HTTPRoute` status, and sampled request distribution. |
| Kind + MetalLB + three Docker networks on a laptop can hit resource limits (inotify watchers, file descriptors, RAM). | `make doctor` target that checks host prerequisites and tunes where possible; document sysctl/ulimit requirements. |
| Gitea in a single container is a single point of failure for the whole demo. | Fine for a demo. Document restore-from-snapshot in the runbook. |
| `AuthorizationPolicy` drift: portal and manual edits could fight. | Portal owns `gitops/mesh-policies/**` exclusively; README states it; ArgoCD `SyncPolicy: prune=true` so manual changes disappear on next sync. |
| Teams assume JWT scopes can be enforced at ztunnel. | Document and demo that JWT, HTTP path, method, host, and external authorization checks require waypoint or gateway L7 enforcement. ztunnel remains L4 service identity and transport security. |
| OAuth access tokens differ across issuers: `scope` string, `scp` array, `permissions`, custom claims, or opaque introspection-only tokens. | Native policy templates must support common JWT claim shapes; opaque or introspection-only tokens go through external authorization. |
| External authorization becomes a latency or availability dependency. | Start with native Istio for simple checks, keep OPA scoped to selected high-value routes, set fail-closed behavior, and surface latency/error metrics in Grafana. |
| CEL-like policy is attractive but implementation-specific. | Treat CEL as an optional `ext_authz` provider or ADR outcome. Do not make low-level EnvoyFilter/CEL the default enterprise recommendation. |
| Cross-cluster failover timing is a function of outlier detection + DNS TTL; visually unsatisfying if it takes 30s. | Tune `OutlierDetection` in the Istio config for fast convergence; confirm with measurement. |
| Exec attention span. | Demo script is **≤ 15 minutes**. Everything else is appendix. |
| Should we show sidecars at all? | **No.** Sidecars are intentionally not part of the story; a one-line mention in the architecture doc is enough. |

---

## 11. Success criteria (how we know we won)

1. Cold-start `make up` → all-green ArgoCD in < 7 minutes on a mid-range laptop, no manual intervention.
2. The full exec demo (Scenes 1–6) runs end-to-end in < 15 minutes from the portal and kubectl only, no YAML edits live.
3. A colleague who has never seen the repo can run the demo on their laptop using only `README.md` within 30 minutes.
4. At least three execs, after watching the demo, can correctly articulate *why* a mesh platform changes their cost/risk profile versus point-to-point app-to-app networking.
5. For the v2 authorization demo, a skeptical API platform reviewer can map each gateway-style control to its mesh equivalent: JWT validation, OAuth scope matching, workload principal binding, job-token handling, policy-engine delegation, and the remaining cases where a gateway is still the right control point.
6. `make demo-jwt-scope`, `make demo-job-token`, and `make demo-opa-authz` provide deterministic PASS/FAIL output and leave the environment resettable through `make reset-demo`.

---

# Appendix A — Coding-agent prompt for v2 authorization extension

The following block is the prompt to hand to the coding agent for the next implementation cycle. Paste this *along with* the full PRD above into the agent's initial context.

```
ROLE
You are a senior platform engineer building a local, self-contained demo that
showcases Istio ambient mode across multiple clusters, bootstrapped end-to-end
by GitOps (ArgoCD), with a self-service portal that brokers app-to-app access
via an owner-approval workflow. The v1 platform is implemented through Phase
11. Your job is to add gateway-style request authorization capabilities for
JWT/OAuth scopes, machine/job tokens, and external policy-engine decisions.

CONTEXT
Read the attached PRD (mesh-showcase-prd.md) in full before writing any code.
Treat the PRD as authoritative. When it and your instincts disagree, ask — do
not silently diverge.

OPERATING PRINCIPLES
1. Work phase by phase, starting at Phase 12 in PRD §9. Do not start Phase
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
12. JWT, OAuth scope, HTTP method/path, and external authorization checks are
   L7 controls. Implement them at the waypoint or gateway, not at ztunnel.
13. Prefer native Istio `RequestAuthentication` and `AuthorizationPolicy`
   before adding external authorization. Use external authorization for opaque
   token introspection, complex ABAC/ReBAC, OPA/Rego, or CEL-like policy.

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
  verbatim talking points and the commands to run per scene; add Scene 7 for
  the authorization extension.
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
- Add portal login/SSO. The v2 scope is request authorization for service and
  job calls, not end-user authentication into the portal.
- Add sidecar-mode Istio anywhere.
- Implement traffic-shift or tuned failover demos with ztunnel-only ambient.
- Use `latest` tags.
- Introduce cloud dependencies.
- Break `make down && make up` determinism.

START
Begin with Phase 12. First update the docs and ADRs that explain the
authorization capability matrix, then implement Phase 13 only after the Phase
12 acceptance test passes.
```

---

# Appendix B — Quick reference for reviewers

- **Istio 1.29** (released Feb 2026) brought ambient multi-network multicluster support to **Beta**, including telemetry improvements and a Kiali guide for ambient multi-network. Single-network multicluster ambient is still Alpha as of this writing. Pin to the latest 1.29 patch.
- **Ambient GA** was Istio 1.24 (Nov 2024). Anything older than 1.28 has meaningful multi-cluster gaps.
- **ztunnel is L4-only.** HTTPRoute weighting, HTTP metrics, L7 policy, retries/timeouts, and tuned outlier-detection/failover behavior require waypoint proxies. For this PRD, `pricing-waypoint` is the required L7 enforcement point for east/west traffic shifting.
- **Ambient multicluster waypoint names must match.** Keep `pricing-waypoint` identically named and GitOps-synchronized in `east` and `west`; route acceptance and traffic distribution are part of the Phase 10 acceptance test.
- **Kind + MetalLB** is the accepted pattern for local `type=LoadBalancer` on Docker; verify each Docker network's subnet before allocating MetalLB pools to avoid collisions.
- **ArgoCD + Gitea** avoids any external Git dependency; the portal commits via Gitea's HTTP API. This is the only piece that would change materially when taking this pattern to a real environment (replace Gitea with GitHub Enterprise / Bitbucket / internal GitLab).
- **JWT and OAuth scope enforcement uses Istio's native security APIs first.** `RequestAuthentication` validates JWTs but must be paired with `AuthorizationPolicy` when credentials are required; `AuthorizationPolicy` can attach to Services for waypoint enforcement and supports `CUSTOM` delegation through MeshConfig extension providers.
- **OPA is the recommended first external policy engine.** The OPA-Envoy plugin implements the Envoy External Authorization API, which aligns with Istio `extensionProviders` and `AuthorizationPolicy action: CUSTOM`.
- **CEL-like policy is real in Envoy but not the proposed default abstraction.** Envoy RBAC supports CEL conditions, but the enterprise demo should prefer Istio APIs and named external authorizers over raw Envoy filter customization.
- **Reference links:** Istio RequestAuthentication (`https://istio.io/latest/docs/reference/config/security/request_authentication/`), Istio AuthorizationPolicy (`https://istio.io/latest/docs/reference/config/security/authorization-policy/`), Istio JWT authz task (`https://istio.io/latest/docs/tasks/security/authorization/authz-jwt/`), Istio external authz task (`https://istio.io/latest/docs/tasks/security/authorization/authz-custom/`), OPA-Envoy (`https://www.openpolicyagent.org/docs/envoy`), Envoy RBAC/CEL (`https://www.envoyproxy.io/docs/envoy/latest/intro/arch_overview/security/rbac_filter.html`).
