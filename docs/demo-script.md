# Demo Script

The executive walkthrough. Each scene = one thing to point at + one talking
point. Total runtime ~15-18 minutes.

---

## Pre-demo Prep (do this BEFORE the audience joins)

```sh
# First demo of the day:
make demo

# Between back-to-back demos (cluster already up):
make reset-demo
```

`make demo` returns when all four URLs are reachable. ~30–60 s on warm clusters.
`make reset-demo` is < 60 s.

When it returns, the terminal prints the four URLs (with deep links) and the
Argo CD admin password. You can re-print this any time with `make creds`.

**Verify before you walk on stage:**

```sh
make status
```

All six lines must be green/`OK`. If anything is yellow or red:

| Line not OK | What to do |
| --- | --- |
| `argocd` | Wait 30 s and re-run; Argo may still be reconciling |
| `east` / `west` | Check `kind get clusters`; run `make resume` if pause+resume |
| `portal` | `make demo` again |
| `demo URLs` | `infra/bootstrap/demo-links.sh start` |
| `traffic-gen` | `kubectl --context kind-east -n traffic-gen rollout restart deployment/traffic-gen` |

**Open four browser tabs in this order:**

1. **Argo CD** — `http://argocd.mesh.local/`. Log in (`admin` / printed
   password). Click *Applications* in the left nav. Sort by name. You should
   see a tile for `mesh-loop-root` plus ~40 children, all green.
2. **Portal** — `http://portal.mesh.local/`. The header has a persona
   dropdown labelled **"Acting as"** with four options:
   `team-commerce`, `team-pricing`, `team-platform`, `team-fulfillment`.
   Leave it on `team-commerce` for now. Click the **Apps** tab in the nav.
3. **Kiali** — paste the Kiali deep link from `make creds` (it pre-filters to
   `checkout, pricing, inventory, traffic-gen` across both clusters and uses
   a 5-minute window). Within 30 s of demo open, you should see at least the
   `traffic-gen → checkout` and `checkout → inventory` edges.
4. **Grafana** — paste the Grafana deep link from `make creds` (lands on
   *Mesh Loop / Cross-cluster Traffic*). Log in (`admin` / `mesh-loop-demo`).
   Set the time picker to **Last 5 minutes**, refresh interval **5s**.

**Why no manual `curl` loop is needed:** a `traffic-gen` Deployment on east
hits `checkout/checkout` every 2 seconds. checkout fans out to `pricing`
(denied at scene zero) and `inventory` (cross-cluster to west). Kiali shows
live edges from the moment the demo opens.

---

## Scene 1 — One Command, Whole Platform (~60 s)

**Tab to use:** Argo CD.

**What to do:** point at the Applications tile grid. Hover `mesh-loop-root`,
then expand its tree (click the app, *App Details* → *Resource Tree*).

**What to say:**
> "This was built by one local command — `make demo`. Three Kubernetes
> clusters, local Git, Argo CD, Istio ambient mode, observability, sample
> apps, the portal, and an ingress. From this point forward, **Argo CD is the
> only thing applying changes to the workload clusters**. Everything you'll
> see me do today goes through Git first."

---

## Scene 2 — Self-Service Onboarding (~90 s)

**Tabs to use:** Portal → Apps, then Argo CD.

**Click sequence in the Portal:**

1. Make sure persona dropdown shows **`team-commerce`**.
2. On the **Apps** tab, the form is already filled with a sample. Override
   the values to:

   | Field | Value |
   | --- | --- |
   | Name | `loyalty` |
   | Owner | `team-commerce` (already set) |
   | Namespace | `loyalty` (auto-fills from name) |
   | Cluster | `east` |
   | Image | `mesh-loop/checkout:0.1.0` (use the dropdown) |
   | Port | `8080` |
   | Replicas | `1` |

3. Click **Commit app manifest**.
4. The right panel shows the unified diff that was just committed to Git, plus
   sync/health status that polls Argo CD.

**Then switch to the Argo CD tab.** In the search box type `loyalty`. Within
~30 s, the `app-east-loyalty` tile goes from `Missing` → `OutOfSync` →
`Syncing` → `Synced/Healthy`.

**What to say:**
> "I just clicked Submit. The portal wrote a Namespace, Deployment, and
> Service to a runtime Git repo. Argo CD picked it up and reconciled it into
> the east cluster. **Nobody ran `kubectl apply`.** The portal is just a
> friendly front-end on top of a GitOps control loop, so every change is
> auditable, reviewable, and revertable in Git."

---

## Scene 3 — Secure By Default (~60 s)

**Tab to use:** Kiali. Make sure the namespace filter still shows `checkout`,
`pricing`, `inventory`, `traffic-gen` and clusters `east`, `west`.

**What to point at:**

The graph has these edges:
- `traffic-gen → checkout`
- `checkout → inventory` (and an edge to `inventory@west`)
- `checkout → pricing` rendered **red** (100% 4xx)

The red edge is the security boundary: checkout has been trying to call
pricing the whole time, and every request is being rejected. The pricing
service is fronted by an ambient **waypoint**, and a scene-zero
`waypoint-default-deny` `AuthorizationPolicy` causes the waypoint to return
**HTTP 403 (`RBAC: access denied`)** for any caller that hasn't been
approved.

**Optional terminal proof** (open a side terminal):

```sh
kubectl --context kind-east -n traffic-gen exec deployment/traffic-gen -- \
  curl -s http://checkout.checkout.svc:8080/checkout | python3 -m json.tool
```

The `pricing` entry shows `"status": 403` (and a body parse error, because
the response body is the literal string `RBAC: access denied`, not JSON).
The `inventory` entry shows `status: 200`.

**Demo-running note — call this out if asked, otherwise keep it tight:**
> The reason we *see* the red edge at all is because pricing is behind an
> L7 waypoint, so the waypoint sees the HTTP request, denies it, and emits
> a request metric with `response_code="403"` that Kiali graphs. **If
> pricing were ambient L4 only (ztunnel and nothing else), the ztunnel
> would TCP-reset the connection before any HTTP exchange, no L7 metric
> would be emitted, and Kiali would show no edge at all** — the original
> "absence of the edge is the security boundary" framing. We picked the
> waypoint design here because Scene 5's deliberate-canary beat needs L7
> enforcement; the trade-off is that the deny is now visible as a 403/red
> edge instead of an invisible L4 RST.

**What to say:**
> "Zero trust is the default state. checkout is *in* the mesh, with workload
> identity, mTLS, the lot. But it cannot reach pricing because no one has
> approved that edge. **In Kiali, that denial shows up as a red edge —
> 100% RBAC errors at the pricing waypoint.** No app code, no firewall
> rules, no NetworkPolicy — just an `AuthorizationPolicy` and a workload
> identity. Now let's grant it."

---

## Scene 4 — Brokered Access (~90 s — the headline scene)

**Tabs to use (in this order):** Portal, Argo CD, Kiali.

**Click sequence in the Portal:**

1. Persona dropdown: **`team-commerce`** (we are the caller's owner).
2. Click the **Access Requests** tab in the nav.
3. The form auto-fills with checkout → pricing. Verify:
   - Caller app: `checkout (east)`
   - Callee app: `pricing (east)`
   - Port: `8080`
   - Path: `/whoami`
   - Justification: any text
4. Click **Submit request**. The right panel ("Inbox") shows the new request
   with status `PENDING`.

**Switch persona to `team-pricing`** (we are now the callee's owner).

5. The pending request appears in the **Inbox** panel with `PENDING` badge.
6. Click **Approve** (the green button next to it).
7. The badge flips to `APPROVED` instantly.

**Switch to the Argo CD tab.**

8. Search `mesh-policy-east-pricing` and click it. The tree refreshes —
   you'll see a new `AuthorizationPolicy` resource child appear, briefly
   `OutOfSync`, then `Synced`. Repeat with `mesh-policy-west-pricing`:
   the **same** `from-checkout` policy lands there too. One approval, two
   clusters.

**Switch to the Kiali tab.**

9. Within ~10–20 s (one traffic-gen tick + one Argo reconcile cycle), a new
   `checkout → pricing` edge appears on the graph. **The exact same call
   that was being denied 30 seconds ago is now allowed.**

**Optional terminal proof** in the side terminal:

```sh
kubectl --context kind-east -n traffic-gen exec deployment/traffic-gen -- \
  curl -s http://checkout.checkout.svc:8080/checkout | python3 -m json.tool
```

The `pricing` entry now shows `status: 200` and a `cluster` field (east or
west, depending on which copy answered). **All** of the responses are 200 —
no 403s, no 503s — because the approval was mirrored to the west cluster
too (more on this below).

**Demo-running note — call this out if the audience asks "but pricing
runs in two clusters?":**
> Pricing is a global service (`istio.io/global=true` on both Service
> copies), so the east waypoint load-balances `checkout → pricing` across
> east and west endpoints. The portal noticed pricing has rows in both
> clusters' app catalog and committed `from-checkout.yaml` to *both*
> `mesh-policies/east/pricing/` and `mesh-policies/west/pricing/` in a
> single approval. If we'd only written the east policy, ~50% of requests
> would land on the west pricing pod, get denied at west's waypoint, and
> come back as 503s. The mirroring is what makes Scene 5 (failover) and
> Scene 5 Beat 3 (deliberate canary) work without a second approval.

**What to say:**
> "The pricing owner approved the request. The portal committed a tight
> waypoint-scoped `AuthorizationPolicy` to Git for caller identity, plus the
> ztunnel companion policy that keeps the port gate at the workload layer
> — and because pricing is a global service, it committed those policies
> to *every* cluster pricing runs in. One click, fleet-wide reconcile.
> Argo CD picked it up in both clusters. **The exact same caller
> traffic that was being denied is now allowed, and you watched the new
> edge appear on the Kiali graph in front of you.** Deny and Revoke walk
> back through the same loop."

> If anything misbehaves live, the same flow is wrapped in
> `make demo-zero-trust` as a Playwright-driven acceptance test. The live
> demo above is the preferred path; the script is for CI/regression.

---

## Scene 5 — Traffic Is The Mesh's Job (and Yours When You Want It) (~3 min)

**Tabs to use:** terminal, Kiali, Argo CD.

Three beats that build on each other — auto, resilient, deliberate. If
you're tight on time, drop Beat 3; the runbook covers it.

> **One-time vocabulary** (call this out once, here, then never again):
> the `pricing` namespace publishes **three** Service VIPs in each
> cluster: `pricing` (the global front door — what every caller uses),
> `pricing-east`, and `pricing-west` (per-cluster addresses for the same
> pods). Beats 1 and 2 only use `pricing`. Beat 3 uses the per-cluster
> names so an operator can address each cluster individually.

### Beat 1 — Auto distribution (~45 s)

**Run in terminal:**

```sh
make demo-call-trace
```

The Make target only forwards `[mesh-loop]` lines to your terminal — the
per-call detail goes to `.logs/demo-call-trace-*.log`. The summary you
care about appears on stdout as a single line:

```
[mesh-loop] global-discovery trace: 30 calls — east: 13, west: 17, other: 0, failures: 0 (success_rate=100.00%)
```

Both `east` and `west` should be > 0 and `failures` should be 0. (If you
want to watch every call scroll by live, run
`MESH_LOOP_VERBOSE=1 make demo-call-trace` or `bash demos/failover.sh trace`
directly.)

**Switch to Kiali** with the namespace filter on
`checkout, pricing, inventory, traffic-gen` and both clusters selected.
You should see:

- `traffic-gen → checkout` (east) — green.
- `checkout → pricing` rendered as **two edges**: one to `pricing`
  in east, one to `pricing` in west. Both green; traffic split roughly
  50/50.
- `checkout → inventory` in east, plus the cross-cluster inventory edge
  to west.

**What to say (pointing at the count and at Kiali):**
> "Same DNS name, `pricing.pricing.svc.cluster.local`. Some answers came
> from east, some came from west. **Kiali shows two edges — same caller,
> two destination clusters, both green.** The mesh decided per-request,
> based on locality and load. The caller doesn't know or care which
> physical cluster served them."

### Beat 2 — Resilience (~60 s)

**Then run:**

```sh
make demo-failover
```

While it runs (~30 s), keep **Kiali** open. The east copy of pricing
scales to zero through GitOps. In Kiali, the east `pricing` node loses
its edge from `checkout` (no replicas left to receive traffic), the
**west** edge stays green, and `checkout → pricing` stays present
overall. The script's success rate stays ≥ 99%.

**Bonus visual — the gateway carrying the cross-cluster traffic:**

```sh
kubectl --context kind-west -n istio-system get gateway istio-eastwestgateway
```

(Shows `PROGRAMMED: True`, address `10.203.255.200`. This is the gateway
ingesting east waypoint traffic on west's side during the failover.)

**What to say:**
> "When east pricing went away through GitOps, checkout kept calling pricing
> and the responding pod identity moved to west. **Every cross-cluster byte
> you saw on the Kiali edge flowed through that single east-west gateway.**
> No DNS change, no caller code change, no manual failover."

### Beat 3 — Deliberate canary (~60 s, optional)

So far the mesh has been choosing. Sometimes you want to choose for it —
a regional regulation pinning traffic to one coast, a canary, a
blue/green cutover.

**Open the Argo CD tab** and search `mesh-policy-east-pricing`. Note the
tree as it stands.

**Then run in terminal:**

```sh
make demo-shift-0-100
```

This commits a single `HTTPRoute` manifest to runtime Git pinning pricing
weights to `0/100` east/west. The route parents the global `pricing`
Service and routes weighted backends to `pricing-east` (weight=0) and
`pricing-west` (weight=100) — the per-cluster Services we named in the
intro. The waypoint enforces those weights at L7.

**Switch to Argo CD** while it reconciles (~10 s). You'll see the new
`HTTPRoute` resource child appear under both `mesh-policy-east-pricing`
and `mesh-policy-west-pricing`, briefly `OutOfSync`, then `Synced`.

The terminal output finishes with the same `[mesh-loop]` summary line
format as Beat 1, this time showing **all-west, no east**:

```
[mesh-loop] traffic-shift 0/100 result: 80 calls — east: 0, west: 80, other: 0, failures: 0
```

**What to say (pointing at the Argo CD diff, then the terminal):**
> "One file in Git. Argo CD reconciled it. The waypoint is now enforcing
> 0/100 east/west — **the exact same caller, the exact same DNS name,
> deliberately steered.** Blue/green, canary, regional cutover — they're
> the same primitive: an `HTTPRoute` weight in Git. Same audit trail,
> same approval workflow, same revert path."

> **If you want to bring it back to a balanced mix on stage**, run
> `make demo-shift-50-50`. It re-commits the route at 50/50 and the
> Kiali edges return to balanced.

**Closer for the whole scene:**
> "Auto by default. Resilient when reality misbehaves. Deliberate when
> you have a reason. Same caller, same DNS, same `HTTPRoute` primitive —
> three operating modes of one platform."

---

## Scene 6 — Gateway-Style Authorization, Inside The Mesh (~5 min)

**Tabs to use:** Portal, Argo CD, Kiali, terminal.

This scene answers the API-platform objection: "An API gateway validates OAuth
tokens and scopes. What does the mesh do?"

**Presenter setup before this scene:**

- In Kiali, use the graph link from `make creds`.
- Set the namespace filter to **`checkout`, `pricing`, `inventory`,
  `authz-system`**. It is okay if `traffic-gen` still appears as an outside
  caller; ignore it for this scene.
- Set the time window to **Last 5 minutes** or **Last 10 minutes**.
- Use **Workload graph**. Ambient traffic may render some waypoint hops as TCP
  edges; the terminal PASS lines are the deterministic proof of JWT decisions.

### Beat 1 — Show the portal can request token-aware policy

This beat is a UI walkthrough. It shows the new knobs the portal can capture.
The script in Beat 2 is still the deterministic proof.

**Portal click sequence:**

1. Persona dropdown: **`team-commerce`**.
2. Click **Access Requests**.
3. Fill the form:

   | Field | Value |
   | --- | --- |
   | Caller app | `checkout (east)` |
   | Callee app | `inventory (east)` |
   | Port | `8080` |
   | Path | `/stock` |
   | Token mode | `user JWT` |
   | Methods | `GET` |
   | Required scopes | `inventory:read` |
   | Audiences | `mesh-loop-inventory` |
   | Propagate original user token downstream | checked |
   | Justification | `Checkout needs customer inventory with user context.` |

4. Click **Submit request**.
5. In the right-side **Inbox**, verify the new row says:
   `user-jwt · scopes: inventory:read · audiences: mesh-loop-inventory · methods: GET`.
6. Persona dropdown: **`team-fulfillment`**. This is the inventory owner.
7. Click **Approve** on the new checkout-to-inventory request.

**Switch to Argo CD.**

1. Search `mesh-policy-east-inventory`.
2. Open the app and look at the resource tree.
3. You should see a generated `AuthorizationPolicy` named `from-checkout`
   and its ztunnel companion `from-checkout-ztunnel`.
4. Click `from-checkout` and look for the policy shape:
   - source principal is `mesh.local/ns/checkout/sa/default`;
   - path is `/stock`;
   - method is `GET`;
   - conditions include `request.auth.principal`, `request.auth.claims[scp]`
     with `inventory:read`, and `request.auth.audiences` with
     `mesh-loop-inventory`.

**What to say:**
> "This is the portal-side equivalent of the scope fields an API platform team
> would configure in a gateway. The request is not just checkout to inventory.
> It says checkout may call `/stock`, but only when the forwarded user token
> has the inventory audience and the `inventory:read` scope. The portal turns
> that into GitOps-managed Istio policy."

### Beat 2 — Prove end-user OAuth/OIDC scope enforcement

**Run in terminal:**

```sh
make demo-jwt-scope
```

This script commits the complete Phase 14 policy set through runtime Gitea,
waits for Argo CD, and exercises this flow:

```text
external user token
  -> mesh-authz-ingress Gateway
  -> checkout
  -> pricing waypoint
  -> inventory waypoint
  -> inventory app-level tenant/customer authorization
```

**Watch these PASS lines in the terminal:**

- `missing token is denied at ingress`
- `wrong issuer token is denied at ingress`
- `wrong audience token is denied at ingress`
- `missing checkout:order scope is denied at ingress`
- `valid user token reaches checkout, pricing, and inventory`
- `downstream waypoints deny when checkout drops the user token`
- `downstream waypoints deny missing downstream scopes`
- `inventory app performs tenant/customer authorization after mesh checks`
- `valid token from unapproved workload is denied by downstream waypoint`
- `inventory logs include application-level authorization denial`

**Switch to Argo CD. Search and show these apps:**

- `mesh-policy-east-checkout-authz`: ingress `RequestAuthentication` and
  `AuthorizationPolicy` for the external user token.
- `mesh-policy-east-pricing`: pricing waypoint JWT/scope policy.
- `mesh-policy-east-inventory`: inventory waypoint JWT/scope policy.

All three should be `Synced/Healthy`.

**Switch to Kiali and refresh. What to point at:**

- `mesh-authz-ingress-istio -> checkout`: external request entered through the
  ingress Gateway before reaching checkout.
- `checkout -> pricing-waypoint -> pricing`: pricing is protected by the
  waypoint; the terminal proved pricing denies missing or dropped user tokens.
- `checkout -> inventory-waypoint -> inventory`: inventory is protected by the
  waypoint; the terminal proved missing downstream scopes are denied there.
- `inventory -> mesh-token-issuer`: inventory fetched JWKS before performing
  its app-level tenant/customer authorization.
- Red 403 edges may be visible for denied cases. That is expected. The exact
  red edge placement can vary in ambient/Kiali because waypoint and HBONE hops
  may render as TCP plus HTTP edges. Do not narrate the graph as the source of
  truth for individual JWT failure reasons; narrate the terminal PASS lines for
  that.

**What to say:**
> "The graph shows where enforcement lives: ingress before checkout, waypoints
> next to pricing and inventory, and the inventory app still doing the
> tenant/customer decision. The terminal output is the policy proof: no token,
> bad issuer, bad audience, missing edge scope, dropped downstream token,
> missing downstream scope, and wrong workload are all denied at the expected
> layer."

### Beat 3 — Prove external CI/CD OIDC job-token authorization

**Run in terminal:**

```sh
make demo-job-token
```

This simulates a GitHub Actions-style runner calling from outside the mesh.
The caller has no Istio source principal at ingress. Its identity is the signed
OIDC token.

**Watch these PASS lines in the terminal:**

- `missing CI token is denied at ingress`
- `expired CI token is denied`
- `wrong-audience CI token is denied`
- `wrong-repository-owner CI token is denied`
- `wrong-repository CI token is denied`
- `wrong-ref CI token is denied`
- `wrong-environment CI token is denied`
- `missing-machine-scope CI token is denied`
- `valid GitHub Actions-like OIDC token reaches pricing`
- `valid CI token from unapproved in-mesh workload is denied`

**Switch to Argo CD. Search and show these apps:**

- `mesh-policy-east-github-actions-authz`: ingress Gateway route and JWT policy
  for the fake GitHub Actions caller.
- `mesh-policy-east-pricing`: pricing policy requiring the gateway path and
  GitHub OIDC claims before pricing is reached.

**Switch to Kiali and refresh. What to point at:**

- `mesh-authz-ingress-istio -> checkout`: the external OIDC caller entered
  through the authz ingress path.
- `checkout -> pricing-waypoint -> pricing`: the backend is still protected by
  service-mesh policy after ingress accepts the job token.
- `mesh-loop-authz-curl -> pricing-waypoint` may appear with a denied edge from
  the bypass test. That is good evidence: a valid token from the wrong in-mesh
  workload is still denied.

**What to say:**
> "A CI/CD job or batch runner outside the cluster usually does not have mesh
> identity. That is fine when it has an OIDC JWT from a trusted issuer. The
> ingress policy can authorize by repository owner, repository, ref,
> environment, audience, and machine scope. Once the request is inside the
> mesh, backend policy still prevents bypass."

**Close the scene:**
> "So the replacement claim is scoped. We are not replacing every
> API-management feature. But for internal service APIs and trusted automation,
> the mesh can enforce the gateway-style controls that matter: JWT validation,
> OAuth scope checks, workload binding, job-token federation, and an extension
> point for OPA or CEL-like policy."

---

## Reset & Replay

```sh
make reset-demo
```

Returns runtime Git, the portal DB, and Kiali graph state to scene zero in
< 60 s. Argo CD reconciles back automatically.

> "The whole story can be replayed. Runtime Git returns to the
> source-controlled baseline, the portal database is reseeded, Argo CD
> reconciles the clusters back, and the traffic generator picks up where it
> left off."

## Pause & Resume (across a laptop sleep)

```sh
make pause
# close the laptop, walk to lunch
make resume
```

> "All state survives. Resume restarts the Kind nodes, refreshes Argo CD,
> and republishes the demo URLs."

---

## During-demo Cheat Sheet

Print this and tape it to the side of your screen.

**Scene 5 beats in order:**

1. `make demo-call-trace` — auto distribution.
2. `make demo-failover` — resilience.
3. `make demo-shift-0-100` — deliberate canary (optional). Bring back with `make demo-shift-50-50`.

**Authorization scene commands:**

1. `make demo-jwt-scope` — end-user JWT, OAuth scopes, propagation, app-level authorization.
2. `make demo-job-token` — GitHub Actions-like OIDC job token.

| If this happens | Do this |
| --- | --- |
| You scrolled past the password | `make creds` |
| You're not sure something is healthy | `make status` (six lines, all should be `OK`) |
| A demo URL returns 503 / dead tab | `make status`, then `infra/bootstrap/demo-links.sh start` |
| Kiali shows no edges | Look at `traffic-gen` line in `make status` — if not OK, restart traffic-gen |
| The wrong scene state on the second demo | `make reset-demo` |
| Something fully wedged | `make down && make up && make demo` (~5 min cold) |
| The audience asks "what is `traffic-gen`?" | "Synthetic load source so the mesh is never quiet — production would have real users." |
| The audience asks "why three pricing Services?" | "`pricing` is the global front door, `pricing-east` / `pricing-west` are per-cluster handles for canaries. Beats 1–2 use the global one, Beat 3 uses the per-cluster ones." |
