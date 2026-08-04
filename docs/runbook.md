# Runbook

## Phase 1 Checks

- `make doctor` verifies Docker, Kind, kubectl, and Docker daemon reachability.
- `make status` prints node status and MetalLB resources for each cluster.
- `make down && make up` recreates the Phase 1 environment from scratch.

## Phase 2 Checks

- `make acceptance-phase02` verifies Gitea clone access from inside `mgmt` and
  validates a test certificate against the generated demo CA chain.
- Gitea runs in namespace `mesh-git` on `kind-mgmt`.
- The in-cluster Git URL is `http://gitea.local/mesh/gitops`.

## Phase 3 Checks

- `make acceptance-phase03` verifies Argo CD readiness, workload cluster
  registration, root app health, and no generated child Applications.
- Argo CD runs in namespace `argocd` on `kind-mgmt`.
- The root app is `mesh-loop-root`.

## Phase 4 Checks

- `make acceptance-phase04` verifies the `east` platform apps, Istio ambient
  pods, Kiali reachability, and ztunnel mutual TLS metrics for a test namespace.
- Istio runs in `istio-system` on `kind-east`.
- Kiali is reachable through the mgmt ingress at `http://kiali.mesh.local/kiali/`.
  For raw access in this phase before the ingress is up, use
  `kubectl --context kind-east -n istio-system port-forward svc/kiali 20001:20001`.

## Phase 5 Checks

- `make acceptance-phase05` verifies both workload-cluster platform apps,
  ambient east-west gateways, reciprocal remote secrets, east-to-west mTLS
  traffic, and Kiali graph visibility.
- East-west gateways run as Gateway API `Gateway` resources named
  `istio-eastwestgateway` in `istio-system` on both workload clusters.
- Remote cluster credentials are generated during `make up` from local
  workload-cluster service account tokens and mirrored into local Gitea under
  `platform/<cluster>/remote-secrets/`.
- Kiali's direct Helm chart reads remote kubeconfigs from
  `kiali-multi-cluster-secret`; the labeled `kiali-remote-secret-*` manifests
  remain present for auditability and acceptance checks.
- Kiali graph traffic depends on Prometheus scraping the GitOps-managed
  `istio-ztunnel` PodMonitor in `observability`.

## Common Issues

- If Docker network creation fails with an overlap error, another local Docker
  network is already using one of `10.201.0.0/16`, `10.202.0.0/16`, or
  `10.203.0.0/16`.
- If MetalLB pods are pending, run `make status` and inspect the
  `metallb-system` namespace in the affected cluster.
- If Gitea API setup fails, check `kubectl --context kind-mgmt -n mesh-git logs
  deploy/gitea`.
- If `gitea.local` does not resolve from a pod, check the ExternalName service
  with `kubectl --context kind-mgmt -n local get service gitea`.
- If the root app is not syncing, inspect it with `kubectl --context kind-mgmt
  -n argocd describe application mesh-loop-root`.
- If cluster registration fails, verify `argocd-cluster-east` and
  `argocd-cluster-west` exist in the `argocd` namespace.
- If Phase 4 apps do not appear, verify `argocd-cluster-east` has label
  `mesh-loop.dev/platform-enabled=true`.
- If Phase 5 west apps do not appear, verify both `argocd-cluster-east` and
  `argocd-cluster-west` have label `mesh-loop.dev/platform-enabled=true`.
- If remote cluster sync or east-to-west traffic fails, verify the Kind node
  containers are attached to the opposite workload Docker network with
  `docker inspect east-worker west-worker`.
- If east-west gateways stay pending, inspect the Gateway API resources with
  `kubectl --context kind-east -n istio-system get gateway,svc,pods` and repeat
  for `kind-west`.
- If ambient test traffic succeeds but mTLS metrics are missing, inspect the
  ztunnel pod on `east-worker` and port-forward port `15020`.
- If the Kiali graph is empty while ztunnel metrics exist on the pod, inspect
  Prometheus targets for `podMonitor/observability/istio-ztunnel`.

## Phase 6 Checks

- `make acceptance-phase06` verifies the app ApplicationSet, sample app
  rollouts, ambient namespace labels, checkout's MetalLB endpoint, and Kiali
  workload visibility.
- Sample images are built locally as `mesh-loop/checkout:0.1.0`,
  `mesh-loop/pricing:0.1.0`, and `mesh-loop/inventory:0.1.0`, then loaded into
  the relevant Kind clusters during `make up`.
- If a sample app is stuck in `ImagePullBackOff`, rerun `make up` and confirm
  `infra/bootstrap/56-sample-images.sh` completed.
- If `checkout` has no external IP, inspect `kubectl --context kind-east -n
  checkout get service checkout` and MetalLB speaker logs on `east`.

## Phase 7 Checks

- `make acceptance-phase07` verifies the portal API deployment, Gitea token
  Secret, `POST /apps` onboarding path, `GET /apps`, and the committed
  generated YAML in Gitea.
- The portal API runs in `portal` on `kind-mgmt`; inspect it with
  `kubectl --context kind-mgmt -n portal get deploy,svc,pvc,pods`.
- If the portal pod is in `ImagePullBackOff`, rerun `make up` and confirm
  `infra/bootstrap/57-portal-api.sh` built and loaded
  `mesh-loop/portal-api:0.1.0`.
- If `POST /apps` returns a 502, check `portal/portal-gitea-token`, then
  inspect `kubectl --context kind-mgmt -n portal logs deploy/portal-api`.

## Phase 8 Checks

- `make acceptance-phase08` verifies the frontend deployment, Nginx `/api`
  proxy, browser onboarding flow, Argo CD app health, and running workload.
- The portal frontend runs in `portal` on `kind-mgmt`; inspect it with
  `kubectl --context kind-mgmt -n portal get deploy,svc,pods`.
- The UI is published through the mgmt ingress at `http://portal.mesh.local/`.
  As a fallback when the ingress is unavailable, port-forward directly with
  `kubectl --context kind-mgmt -n portal port-forward svc/portal-web 8080:80`
  and open `http://127.0.0.1:8080`.
- If the UI cannot show sync status, inspect the backend RBAC in `argocd`:
  `kubectl --context kind-mgmt -n argocd get role,rolebinding
  portal-api-argocd-reader`.
- If an onboarded app remains `Missing`, inspect the apps ApplicationSet
  refresh annotation and controller logs:
  `kubectl --context kind-mgmt -n argocd logs deploy/argocd-applicationset-controller`.

## Phase 9 Checks

- `make acceptance-phase09` runs `make demo-zero-trust`, which verifies
  deny-before-approval, browser submit/approve, Git policy commit, Argo CD
  policy sync, live traffic success, deny, revoke, and deny-after-revoke.
- Approved grants are committed under
  `mesh-policies/<callee-cluster>/<callee-app>/from-<caller>.yaml` in the
  runtime Gitea repo and reconciled by the `mesh-loop-policies` ApplicationSet.
- The pricing baseline deny policy is
  `gitops/mesh-policies/<cluster>/pricing/00-default-deny.yaml`.
- If a grant is committed but traffic stays denied, inspect the policy app:
  `kubectl --context kind-mgmt -n argocd describe application mesh-policy-east-pricing`.
- If approval succeeds in the UI but no child policy appears, check the
  ApplicationSet refresh path:
  `kubectl --context kind-mgmt -n argocd get applicationset mesh-loop-policies -o yaml`.
- If the policy app stays on an old revision, inspect the hard-refresh
  annotation on `mesh-policy-east-pricing`.
- If the demo script fails at the browser step, rerun
  `npm --prefix portal/web exec -- playwright install chromium` and inspect
  `portal/web/test-results/`.

## Phase 10 Checks

- `make acceptance-phase10` runs `make demo-failover`, verifies the Phase 10
  Grafana dashboard ConfigMaps in both workload clusters, and verifies all
  three traffic-shift presets against live checkout-to-pricing traffic.
- `make demo-failover` approves checkout-to-pricing access for both east and
  west through the portal API, starts a fresh curl pod in `east/checkout`,
  commits `east/pricing` replicas to zero in runtime Gitea, and requires the
  failover call loop to stay at or above 99% success with west responses only.
  Cleanup restores the runtime Git replica count to one.
- `make demo-call-trace` runs the same setup without scaling east down and
  prints repeated `/whoami` responses by cluster and pod.
- `make demo-shift-90-10`, `make demo-shift-50-50`, and
  `make demo-shift-0-100` commit `90-traffic-shift.yaml` to runtime Gitea under
  `mesh-policies/<cluster>/pricing/`, refresh the relevant policy app, wait for
  the waypoint-backed `HTTPRoute` to be accepted in each cluster, and sample
  traffic from an east `checkout` curl pod until the observed split matches the
  requested weights.
- If failover returns certificate or HBONE errors after a long-lived pause,
  rerun `make demo-failover`; the script restarts ztunnel, east-west gateways,
  and pricing pods before measuring traffic so workload certificates are
  refreshed.
- If traffic-shift presets do not reconcile, inspect
  `kubectl --context kind-mgmt -n argocd describe application mesh-policy-east-pricing`
  and the equivalent west application.
- If traffic-shift sampling fails with a missing checkout grant, run Scene 5 or
  `make demo-failover` first. The sampler uses the same
  `mesh.local/ns/checkout/sa/default` identity as checkout.
- If pricing returns 503 from the waypoint, inspect ztunnel logs for policy
  rejections. Scene zero should include `allow-pricing-waypoint` plus
  `waypoint-default-deny` in each pricing policy app.
- If Kiali shows Scene 5 Beat 3 (deliberate canary) as TCP instead of an mTLS
  HTTP edge, treat it as a Kiali/ambient visualization limitation for HBONE
  and waypoint traffic. Verify policy status and traffic with `HTTPRoute`
  conditions, waypoint readiness, and the demo sample output.
- If Grafana dashboards are absent, inspect `east-istio-podmonitors` and
  `west-istio-podmonitors`; those GitOps apps sync the whole
  `platform/<cluster>/observability` path, including dashboard ConfigMaps.
- If Kiali or Grafana show no pricing HTTP traffic while checkout calls return
  `status: 200`, verify `podmonitor/istio-waypoints` exists in each
  `observability` namespace. Pricing L7 metrics are emitted by the waypoint,
  not by the application pod.

## Phase 11 Checks

- `make acceptance-phase11` runs the lifecycle sequence from the PRD:
  `make up`, `make demo`, `make reset-demo`, `make pause`, `sleep 60`,
  `make resume`, and `make nuke`. It intentionally destroys the local demo
  environment at the end.
- `make demo` runs `doctor`, reconciles `make up`, blocks until the four demo
  URLs return 200/302 through the mgmt ingress, manages `/etc/hosts` aliases
  when possible, and prints URLs + credentials.
- The four URLs are published by an ingress-nginx DaemonSet on
  `mgmt-control-plane` (host port 80). There is no `kubectl port-forward` in
  the demo path. See `docs/decisions/0006-ingress-published-demo-urls.md`.
- `make demo` attempts a non-interactive `/etc/hosts` update for
  `portal.mesh.local`, `argocd.mesh.local`, `kiali.mesh.local`, and
  `grafana.mesh.local`. If sudo would prompt, it warns and you can use
  `sudo make demo-hosts` once per machine. `MESH_LOOP_SKIP_HOSTS=1` falls
  back to using Host headers on `http://127.0.0.1/`.
- `make creds` re-prints URLs (including Kiali graph and Grafana dashboard
  deep links) and the Argo CD admin password. Safe to run any time.
- `make status` is a one-screen health summary: Argo CD sync/health counts,
  ambient namespace count and east-west gateway state per cluster, portal DB
  row counts, demo URL reachability, and traffic-gen request rate. `VERBOSE=1`
  prints the full kubectl-get dump.
- `make reset-demo` force-pushes the source-controlled `gitops/` baseline back
  into runtime Gitea, removes the portal SQLite DB, restarts the API to reseed
  sample rows, hard-refreshes Argo CD, and verifies that scene-zero apps,
  default-deny pricing policies, traffic-gen, and the ingress stack are all
  reconciled.
- `make pause` stops Kind containers. `make resume` restarts them, refreshes
  the root Argo CD app, and re-publishes demo links when `.demo/enabled`
  exists.
- `make down` removes demo host aliases when it can do so non-interactively.
  `make nuke` also removes local `mesh-loop/*` images and `.demo/`.
- If a demo URL is unhealthy, run `make status` to see which one. To force a
  re-publish: `infra/bootstrap/demo-links.sh stop && infra/bootstrap/demo-links.sh start`.

## Five-cluster federation target — local demo

Mesh Loop is a disposable owner-operated laptop demo. The normal lifecycle is:

```sh
make federation-demo-reset
make federation-acceptance-p6
make federation-down
```

`federation-demo-reset` removes only the exact five federation clusters, seven
dedicated networks, and ignored federation state, then rebuilds the target to
the trust-only denied starting state. `federation-acceptance-p6` drives the
cross-domain `503 → 403 → 200 → sibling 403 → revoke 403` proof and leaves the
target revoked. See [the concise demo script](federation-demo-script.md).

## Optional P7 engineering history — not a demo completion gate

This section applies only to the isolated `mgmt`, `b01-a`, `b01-b`, `b02-a`,
and `b02-b` sidecar target. The earlier ambient phase commands are retired and
are not a rollback or completion gate. Never invoke them from target acceptance,
and never mutate retained `east` or `west` state from a federation target
command.

### Frozen inputs

- Kubernetes: `v1.35.0` on all five federation clusters.
- Pinned/final Istio: `1.30.3`; adjacent canary: `1.29.6`.
- P7 rotation ID: an immutable ID such as `p7-20260804-release4`.
- Every live command receives exact source and runtime Git SHAs. Do not use a
  branch name, `HEAD`, or an abbreviated SHA as an acceptance input.

### Read-only upgrade preflight

Run preflight before requesting a change window. It verifies both distributions,
both supported upgrade directions, owned-cluster scope, rotation/emergency/TTL
state, four-Application reconciliation, no revision residue, exact xDS
association, and the complete security matrix. It writes only an ignored local
snapshot under `.demo/federation/p7/upgrade/<run-id>`.

```sh
make \
  P7_RUN_ID=<YYYYMMDDTHHMMSSZ-p7-upgrade-slug> \
  P7_ROTATION_ID=<rotation-id> \
  P7_RUNTIME_REVISION=<40-character-runtime-sha> \
  P7_SOURCE_REVISION=<40-character-source-sha> \
  federation-p7-upgrade-preflight
```

A passing preflight is not approval to install a canary.

### Approval-gated mixed-version rehearsal

The live rehearsal is a serial topology mutation. Obtain explicit operator
approval for the change window, confirm the preflight snapshot and gateway
Service identities, and then supply the exact approval contract expected by
`infra/bootstrap/federation/62-upgrade-canary.sh`.

```sh
make \
  P7_UPGRADE_APPROVAL=<exact-approved-contract> \
  P7_RUN_ID=<same-preflight-run-id> \
  P7_ROTATION_ID=<rotation-id> \
  P7_RUNTIME_REVISION=<40-character-runtime-sha> \
  P7_SOURCE_REVISION=<40-character-source-sha> \
  federation-p7-upgrade-canary
```

The runner installs revision `p7-1-29-6` on `b01-a`, proves its mixed-version
matrix, then does the same on `b02-a`. It restores `b01-a` and proves the
remaining `b02-a` canary before restoring `b02-a`. Completion requires every
control plane, gateway, and workload proxy at `1.30.3`, default injection
selectors restored, the two gateway Services stable at their captured UID,
ClusterIP, and load-balancer IP, all adjacent-revision resources absent, and the
final security matrix passing. While a domain canary is active, the runner
stages only an exact, run-owned `istio-p7-1-29-6` MeshConfig on its pinned peer.
This lets revisioned remote discovery retain the peer's business trust domain;
the matrix verifies the exact remote SPIFFE service account through Istiod's
structured endpoint state before testing routes. Restoration removes this
temporary ConfigMap and refuses to delete any object not owned by the run.

Remote discovery Secrets must not carry
`kubectl.kubernetes.io/last-applied-configuration`: that client-side apply
annotation copies credential data into metadata. Federation bootstrap uses
server-side apply, removes the legacy annotation explicitly, and the live gates
fail closed if it is present.

Any failure after the first mutation triggers restoration of both canary
clusters and a final matrix. If the state file says `recovery-required`, preserve
the live state and use the same approved window and frozen inputs:

```sh
make \
  P7_UPGRADE_APPROVAL=<exact-approved-contract> \
  P7_RUN_ID=<same-preflight-run-id> \
  P7_ROTATION_ID=<rotation-id> \
  P7_RUNTIME_REVISION=<40-character-runtime-sha> \
  P7_SOURCE_REVISION=<40-character-source-sha> \
  federation-p7-upgrade-restore
```

Do not rotate roots, change workload authorization, upgrade Kubernetes, or run
clean-room destruction in the same change window.

### Rotation, emergency recovery, and restart checks

- `make federation-p7-static` validates the bounded rotation, restart, upgrade,
  and clean-room contracts without cluster mutation.
- Root rotation is B01-only and ordered: shorten the rehearsal TTL, prepare,
  overlap, rotate `b01-a`, rotate `b01-b`, lifetime-gated retirement, then
  restore normal TTL. Every stage invokes the full live matrix.
- Emergency revoke removes the complete public-root relationship; recovery
  restores it. Authorization-only denial is not relationship revocation.
- `make federation-p7-restart` stops only `b01-a`, proves new connections through
  `b01-b`, restores and matrices it, then repeats in the opposite order.

### Release boundary

`make federation-acceptance-p7` is destructive to the isolated federation
target. It must run only with its exact confirmation contract, after live
upgrade acceptance and evidence capture. It proves exact target nuke,
target-only clean-room P0-P6 reproduction, non-target inventory parity, and the
retained secure grant-revoked terminal state. It never runs the retired ambient
`up`, `demo`, `status`, or `smoke` lifecycle.

Retained legacy `east`/`west` clusters and networks are not target evidence and
do not block target acceptance. A non-target `mgmt` does block startup because
the canonical target owns that name. If an interrupted retired-baseline
rehearsal created that collision, remove only the run-owned `mgmt` cluster and
`mesh-mgmt` network as aborted-run cleanup. Do not remove `east`, `west`,
`mesh-east`, or `mesh-west` until the target is proven and a separate retirement
operation is explicitly approved and documented.

The lifecycle writes a sanitized, run-scoped manifest plus the exact P5 GitOps
sequence and P6 effective/probe artifacts under
`.demo/federation/evidence/<run-id>/`. After it passes, validate the retained
live target and artifacts with the same immutable tuple:

```sh
make \
  P7_TARGET_SHA=<clean-room-target-sha> \
  P7_RUN_ID=<same-clean-room-run-id> \
  federation-p7-evidence-validate
```

The validator fails on missing files, duplicate/unknown P5 or P6 rows,
source/runtime drift, unsafe remote-Secret metadata, adjacent revision residue,
credential patterns, artifact-digest drift, nonexistent/non-ancestral GitOps
revisions, or a non-revoked terminal state. It also reruns the live bound-root,
SDS, SNI/SAN, pass-through, exact-principal, reverse, negative, and revoked
authorization matrices; stored JSON alone cannot satisfy it. Its report records
the named assertion count and requires zero unknown or missing required
artifacts. Credential scanning is quiet so rejected content is never echoed.

The P7 commands above are preserved for engineering diagnosis. Mixed-version
rehearsal, HA/resilience, rotation, clean-room replay, evidence validation, and
production-style sign-off are not required to complete or run the local demo.
