# Phase 11 Follow-up - Demo Reliability Hardening

## What Changed

- Replaced `kubectl port-forward` plumbing with an ingress-nginx controller on
  the management cluster. The four demo URLs (Portal, Argo CD, Kiali,
  Grafana) are now published by GitOps-managed Ingress resources behind
  ingress-nginx 4.13.2 on `mgmt-control-plane`, with kind `extraPortMappings`
  binding the worker's 80/443 to the host.
- Carved two static MetalLB IPs out of the east pool (`10.202.255.210` for
  Kiali, `10.202.255.211` for Grafana), promoted both Services to type
  LoadBalancer, and added a `Service` + manually-managed `Endpoints` bridge
  in a new `ingress-bridges` namespace on `mgmt` so the management ingress
  can reach those workload-cluster URLs.
- Patched Argo CD's `resource.exclusions` in `40-argocd.sh` to keep every
  upstream default exclusion *except* `Endpoints` and `EndpointSlice`. Without
  this patch, GitOps cannot ship the cross-cluster bridge resources because
  the default Argo CD exclusion list strips both.
- Rewrote `infra/bootstrap/demo-links.sh` to manage `/etc/hosts` only. No
  port-forwards are started, supervised, or torn down. Added a `make
  demo-hosts` target so the only privileged operation is a clearly-isolated
  one-time sudo step.
- Bumped Kiali's `server.web_port` to 80 and set `web_schema: http` so Kiali
  generates correct self-referential URLs behind the ingress. Bumped
  Grafana's `grafana.ini.server.root_url` to `http://grafana.mesh.local/` for
  the same reason.
- Added host port 80 / 443 checks to `make doctor` with a Docker-owned
  exception so warm bring-ups still pass.
- Added a continuous traffic generator on east as a GitOps-managed platform
  component. `gitops/platform/east/traffic-gen/` deploys a small
  `curlimages/curl` Deployment in an ambient-labeled `traffic-gen` namespace
  that loops `GET /checkout` against `checkout.checkout.svc:8080` every two
  seconds. checkout fans out to pricing (denied at scene zero by the
  `default-deny` AuthorizationPolicy) and inventory (cross-cluster to west via
  the east-west gateway), so Kiali shows live TCP edges, the zero-trust deny
  on pricing, and the cross-cluster green edge to inventory the moment the
  demo opens. Without this, Kiali was empty and Scenes 3, 4, 5, and 6 had
  nothing to point at.
- Updated `tests/acceptance/phase11.sh` to probe the four URLs through the
  ingress (Host header on `127.0.0.1:80`) instead of the legacy localhost
  ports.
- Updated `README.md`, `docs/demo-script.md`, and `docs/runbook.md` to the
  clean URLs and documented the `MESH_LOOP_SKIP_HOSTS=1` / Host header
  escape hatch.
- Replaced the Phase 0 `make smoke` placeholder with a real live-stack smoke
  test that verifies Argo CD health, ambient namespaces, pricing waypoint
  readiness, checkout reachability, and the four demo hostnames.
- Fixed a pre-existing nginx proxy regression in `portal/web/nginx.conf`:
  using a variable in `proxy_pass` made nginx skip the `/api/` prefix
  rewrite, so every portal API request returned 404. Added an explicit
  `rewrite ^/api/(.*)$ /$1 break;`.

## What Surprised Me

- Argo CD 3.x ships with both `Endpoints` and `EndpointSlice` in the default
  `resource.exclusions`. The exclusion log message
  (`Resource ... is excluded in the settings`) is the only signal — neither
  Application sync state nor the UI flags the missing resources. Discovering
  this took staring at `kubectl describe application` output for the bridge
  Application.
- kind `extraPortMappings` are baked in at cluster-create time. There is no
  in-place upgrade — adopting host port 80 publication on an existing demo
  requires `kind delete cluster --name mgmt && make up`. East and west are
  unaffected.
- nginx's behavior with a variable in `proxy_pass` (deferred DNS resolution)
  silently disables the location-prefix rewrite that normally strips the
  `/api/` part. The Phase 11 commit added the variable to make resume more
  resilient to brief CoreDNS gaps and accidentally introduced the 404
  regression.
- All three kind clusters' nodes are already attached to every Docker
  network the project creates, so cross-cluster L4 routing to MetalLB IPs
  worked out of the box once the bridge Services existed. No host network
  attachment dance was required.

## Deviations

- The PRD §4.1 places Kiali / Prometheus / Grafana on `mgmt`. The
  implementation runs them per workload cluster instead, which is what the
  east-side Kiali multi-cluster config already expects. Rather than relocate
  observability, this iteration left Kiali and Grafana on east and bridged
  to them from `mgmt` via static MetalLB IPs. The user-facing URL semantics
  match the PRD; the topology behind the URL is per-cluster.

## Acceptance

- `kind delete cluster --name mgmt && make up && make demo` brings the stack
  to all-green Argo CD with no `kubectl port-forward` running anywhere.
- Manual smoke (against the live stack):
  - `curl -H "Host: portal.mesh.local" http://127.0.0.1/` -> 200
  - `curl -H "Host: argocd.mesh.local" http://127.0.0.1/` -> 200
  - `curl -H "Host: kiali.mesh.local" http://127.0.0.1/kiali/` -> 200
  - `curl -H "Host: grafana.mesh.local" http://127.0.0.1/login` -> 200
  - `POST /api/v1/session` against argocd.mesh.local with the printed admin
    password -> 200 with token.
  - `POST /api/apps` against portal.mesh.local with a sample payload -> 201
    with a Gitea commit SHA.
- `make reset-demo` reconciles all 40 Applications back to Synced/Healthy.
- `make smoke` passes against the live stack.
- `make acceptance-phase11` passes against the new URLs.
