# Phase 11 - Executive Polish

## What Changed

- Implemented `make demo` as a wrapper around `doctor`, `make up`, managed
  port-forwards, and demo URL output.
- Implemented `make reset-demo` to reseed runtime Gitea from local `gitops/`,
  recreate the portal SQLite DB, hard-refresh Argo CD, and verify scene-zero
  apps and pricing policies.
- Added `infra/bootstrap/demo-links.sh` to manage Portal, Argo CD, Kiali, and
  Grafana port-forwards plus optional `/etc/hosts` entries.
- Updated `pause`, `resume`, `down`, and `nuke` so demo links are stopped,
  restored, or removed at the correct lifecycle boundary.
- Made resumed workload-cluster registration and remote-secret generation use
  the Kubernetes API-server certificate SAN IP. Kind nodes can sit on multiple
  local Docker bridges, so the SAN IP is the TLS-safe endpoint after resume.
- Changed the portal web nginx proxy to resolve `portal-api` at request time so
  a brief CoreDNS gap during laptop resume cannot crash-loop the frontend.
- Attached cross-cluster Docker bridges with negative gateway priority so Kind
  nodes keep their own cluster bridge as the default route after resume.
- Reasserted each Kind node's kubelet `--node-ip` from its own cluster bridge
  before cluster registration so Docker interface reordering cannot break
  in-cluster DNS after pause/resume.
- Tuned Argo CD repo-server probes and repeated root-app hard refreshes to
  absorb transient DNS and repo-server latency during local resume.
- Applied regenerated remote-secret manifests directly during resume when the
  mesh namespaces already exist, preventing Kiali from restarting against stale
  remote API endpoints while Argo CD catches up.
- Printed the local Argo CD `admin` password from `make demo` and documented
  the fallback `kubectl` command.
- Loaded all sample workload images into both workload clusters so
  portal-onboarded demo apps can target either `east` or `west`.
- Improved portal onboarding diagnostics by parsing FastAPI error payloads in
  the UI and surfacing Argo CD condition/resource messages in the sync panel.
- Rewrote `docs/demo-script.md` to match the Phase 11 walkthrough and added
  `tests/acceptance/phase11.sh`.

## What Surprised Me

- A fully automatic `/etc/hosts` update is not safe to assume because sudo may
  prompt interactively. The script attempts a non-interactive update and falls
  back to localhost URLs when that is not available.
- `reset-demo` is cleaner and more deterministic when it uses the same runtime
  Git seed path as `make up`, then validates the resulting Argo CD state rather
  than trying to surgically remove each portal-generated file.

## Deviations

- `make demo` prints browser URLs instead of opening browser tabs by default.
  This keeps acceptance non-interactive and avoids host-specific GUI behavior.
  The URLs are stable and are the only browser actions required by the demo
  script.
