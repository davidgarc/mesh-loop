# ADR 0006: Ingress-Published Demo URLs

## Status

Accepted. Supersedes [ADR 0005](0005-localhost-demo-links.md).

## Context

The executive demo needs four URLs reachable on the host browser without
arbitrary port suffixes: Portal, Argo CD, Kiali, and Grafana. ADR 0005 used
`kubectl port-forward` to publish each on a different localhost port
(`:23000`, `:23080`, `:20001`, `:23001`). In practice this was unreliable:

- kubectl's SPDY tunnels dropped without warning during demos, with errors
  like `error forwarding port ... read: connection reset by peer / lost
  connection to pod`. The startup retry loop did not run again afterwards, so
  the tab stayed dead until the next `make demo`.
- `sudo make demo` (required by the `/etc/hosts` edit) left every
  `.demo/port-forwards/*.pid` and every kubectl child process owned by root.
  A subsequent non-sudo run could not stop them, and `stop_one_port_forward`
  failed silently.
- Port suffixes (`:23080`) leaked into the demo narrative, breaking the
  "looks like real hostnames" illusion the PRD §FR-7 calls for.
- Kiali and Grafana actually live on `kind-east`, so the management cluster
  was no longer the single front door for the demo.

`make doctor` also lacked any port-availability check, so contention with the
host's port 80/443 surfaced only as opaque ingress failures later.

## Decision

`make demo` no longer runs `kubectl port-forward`. The four URLs are
published by an ingress-nginx controller running on `mgmt`, which binds host
port 80 / 443 via kind `extraPortMappings`. All four hostnames resolve to
`127.0.0.1` via `/etc/hosts`.

- `infra/kind/mgmt.yaml` adds `extraPortMappings` for 80 and 443 on the
  `mgmt-control-plane` node, plus the `ingress-ready=true` label.
- `gitops/argocd/ingress-nginx.yaml` installs the upstream `ingress-nginx`
  Helm chart (4.13.2) as a DaemonSet on the labeled control-plane node, with
  `hostNetwork: true` and a control-plane toleration. The controller is
  managed by Argo CD like every other platform component.
- `gitops/platform/mgmt/ingress-routes/` holds four `Ingress` objects
  (`portal.mesh.local`, `argocd.mesh.local`, `kiali.mesh.local`,
  `grafana.mesh.local`). Portal and Argo CD route to in-cluster Services.
- Cross-cluster routing for Kiali and Grafana uses a `Service` (no selector)
  + manually-managed `Endpoints` resource in a new `ingress-bridges`
  namespace, pointing at static MetalLB IPs on the east cluster
  (`10.202.255.210` for Kiali, `10.202.255.211` for Grafana). Each kind node
  is already attached to all three Docker networks, so `mgmt` can route to
  east's MetalLB pool without additional plumbing.
- Argo CD's default `resource.exclusions` strips `Endpoints` and
  `EndpointSlice`. `infra/bootstrap/40-argocd.sh` rewrites
  `argocd-cm.resource.exclusions` to the same upstream defaults *minus* the
  network resource block, so the bridge resources reconcile via GitOps.
- `infra/bootstrap/demo-links.sh` is now `/etc/hosts`-only. There are no
  port-forward processes to start, watch, or kill.
- `make demo-hosts` is a one-shot sudo target that adds the four hostnames to
  `/etc/hosts`. `make demo` itself runs as the regular user. If the host
  file cannot be updated, `MESH_LOOP_SKIP_HOSTS=1` plus explicit Host headers
  remain a supported escape hatch.
- `infra/bootstrap/doctor.sh` checks that host ports 80 and 443 are free, or
  held by Docker (recognized by command name `com.docker*`/`docker*`/`vpnkit*`),
  which is the expected case once the mgmt cluster has been created.

## Consequences

- Demo URL reliability is now a function of pod health, not kubectl SPDY
  tunnel liveness. There is nothing on the host process tree to babysit.
- The four demo URLs match the PRD: `http://portal.mesh.local/`,
  `http://argocd.mesh.local/`, `http://kiali.mesh.local/kiali/`,
  `http://grafana.mesh.local/`. No port suffix.
- `make demo` no longer needs sudo. The only privileged step is the one-time
  `make demo-hosts`, which is clearly isolated.
- Switching the kind cluster config requires recreating the `mgmt` cluster
  once when adopting this change (`kind delete cluster --name mgmt && make up`).
  East and west keep their state.
- Two MetalLB IPs in the east pool (`10.202.255.210`, `10.202.255.211`) are
  reserved for the bridge. The pool is `10.202.255.200-250`, so the rest of
  the range remains available.
- The default Argo CD exclusion list is rewritten in place. Any future
  upstream addition to that list (e.g., a new internal Kubernetes resource
  type) must be re-merged manually if we want to track it.
