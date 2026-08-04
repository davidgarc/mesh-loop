# P6 standalone federation portal — LIVE-PROVEN

- Run ID: `20260804T085601-p6-portal-guided`
- Date/time zone: 2026-08-04, America/Chicago
- Baseline Git SHA: `2228362abe9a8c14995b299fffe6e5f58bae6c56`
- Accepted P5 source commit: `a5664f8`
- P6 source commit after acceptance hardening: `c89c19b002c0bb7aaefd607da9e412f0c5f4fabb`
- P6 web toolchain/audit commit: `942f4ca`
- P6 authorization/evidence repair commits: `05217a2`, `0c42d92`, `01303ae`, `ff28c10`, `c7783f3`, `a6cf58c`, `c89c19b`
- Final runtime Git revision: `6bfaa197eb43e55aba5639cc0fb61d7915866e75`
- Final state: bilateral public trust bound; exact B01 checkout grant revoked; B02 default-deny retained

## Portal boundary

P6 adds a standalone API and read-only evidence console under
`portal/federation-api` and `portal/federation-web`. The accepted legacy
`portal/api` and `portal/web` trees are byte-identical to the frozen baseline.
Neither new service is on an application data path.

The API models the two domains, five exact workload identities, two directional
public-root trust relationships, one exact B02-owned grant, four Argo
Applications, and revision-bound effective evidence. It can change only the six
configured runtime-Git paths. Each multi-cluster action is one atomic Gitea
change-files transaction with an expected-head check and per-file blob
preconditions. It never applies a workload object directly.

The API service account can read only the four named Argo Applications and the
sanitized evidence ConfigMap. It has no Kubernetes mutation verb, Secret access,
or workload-cluster credential. The web pod has no service-account token. The
runtime-only Gitea token is mounted only into the API and is not committed.

Mutations require an opaque bearer credential mapped server-side to exactly one
owner. `PKI/Security` and `B02 Pricing Owner` use distinct runtime-only actors;
the request schema rejects caller-supplied owner or approver fields. Missing or
invalid credentials return `401`, and an authenticated PKI actor attempting the
B02-owned grant returns `403` without advancing Git. The API response and commit
message derive the approval owner and subject from the authenticated actor.

The Git writer is the dedicated `federation-portal` Gitea user. Live inspection
reported `is_admin: false`, exact `write` collaborator permission on only
`mesh/federation`, no `federation-portal-*` PAT on the administrative `mesh`
account, and one fresh PAT on the dedicated user.

The web console performs only `GET /federation/state`. It shows desired Git,
Argo reconciliation, and effective live evidence separately; missing, stale,
invalid, or revision-mismatched evidence never becomes current.

## Desired and reconciled sequence

The final accepted run used only portal actions. Every row advanced runtime Git
with a new forward commit and all four Argo Applications reconciled that exact
revision before a live probe ran.

| Stage | Runtime Git revision | Desired change | Live result |
| --- | --- | --- | --- |
| local roots | `aef9fd5fc7744a120fcc7c9b146c97e56b62b304` | both foreign-root bindings removed | four TLS-verification `503`; B02 app logs unchanged |
| trust only | `7ee4bc0602c1f89c46e79377066606ec607c3e5b` | both bounded public-root bindings restored; no grant | four canonical `403` |
| exact grant | `793f045ea520e4ff23c294fa3d17c5bfc3b5a75a` | exact B02 pricing grant present | four canonical `200`; four sibling `403` |
| final revoke | `6bfaa197eb43e55aba5639cc0fb61d7915866e75` | exact grant absent | four canonical `403` |

At the terminal revision all four Applications reported `Synced` and `Healthy`
at `6bfaa197eb43e55aba5639cc0fb61d7915866e75`.

## Effective evidence

The terminal sanitized evidence object is
`mesh-loop.federation.evidence/v1`, evidence revision
`p6-revoked-6bfaa197eb43`, observed at `2026-08-04T14:54:39Z`, and bound to the
exact terminal desired revision. The API reported it as current only after the
live gate published it.

The accepted probe matrix contains:

| Stage | Rows | Evidence |
| --- | ---: | --- |
| trustless | 4 | `503`, certificate verification failure, no destination marker, B02 app unchanged |
| trust only | 4 | `403`, exact original checkout SPIFFE principal, B02 RBAC default-deny |
| exact grant | 4 | `200`, exact original principal and exact `b02-a`/`b02-b` application marker |
| sibling control | 4 | `403`, exact checkout-sibling SPIFFE principal |
| revoked | 4 | `403`, exact original principal absent from both B02 listener matchers |

The API validates the exact cumulative matrix at every checkpoint: 4 rows for
trustless, 8 through trust-only, 16 through exact grant plus sibling, and 20 at
terminal revoke. It verifies exact IDs, routes, outcome/status, principal,
destination marker, failure detail, one revision per stage, shared grant/sibling
revision, distinct historical revisions, and terminal binding to current intent.

The complete P5 negative matrix was rerun at trust-only, grant, and final revoke.
Wrong namespace/service account, the other B02 destination, and reverse B02→B01
remained denied or unroutable. B02 workload-sidecar logs retained the original
`spiffe://b01.mesh.local/ns/checkout/sa/checkout` peer; no gateway or translated
identity appeared.

Both accepted public-root fingerprints remained visible at the terminal bound
state:

- `EB283B291DE3F9ED09D842DD6AED91744AF784AEC843C5C5B15357473D0D9D60`
- `3092E1070FDE030CEA27C7F0C5EA0EF89755D5F9BE4B784EE389099BAC5FB272`

## Convergence failure shields

Six failed attempts were retained as diagnostic evidence rather than counted as
success. Istio SDS and RBAC updates can replace the visible proxy configuration
without draining an already-established cross-cluster connection. Kubernetes
rollout completion can also overlap a terminating old replica, while a naive
`items[0]` selector can still choose it.

The final gate therefore waits for the intended root count and exact B02 listener
matcher, records all old caller pod names, restarts the three B01 caller classes,
and waits for every old pod to be deleted before probing. The full sequence then
passed without retrying an individual failed row.

The repaired acceptance also caught and fixed four portal proof defects: a
newline mismatch between stored approver credentials and their server-side
hashes; a validator that required the terminal 20 rows at intermediate stages;
a hard-coded in-cluster DNS address that made the deployed web proxy return 502;
and UI logic that incorrectly required historical probes to share the terminal
revision. Each failure stopped the gate before acceptance and gained a static,
unit, or browser regression check.

## Deployed browser evidence

The final deployed console was inspected with a headed Chromium session through
the management-cluster Service, not a mocked preview. At desktop and 390px mobile
widths it rendered Desired, Reconciled, and Effective as `Verified`, showed all
four Applications `Synced · Healthy`, and showed all five stage summaries as
`observed 4 × ... · Verified`. Mobile `clientWidth` and `scrollWidth` were both
390, proving no horizontal overflow. The surface exposed no mutation controls.

Retained visual artifacts:

- `output/playwright/p6-federation-desktop.png` — SHA-256 `22e520644e5314f6f599c0bf3b53c7013e96555594f640f539ec992e0abf88eb`
- `output/playwright/p6-federation-mobile.png` — SHA-256 `88674a7de75d2c7f32dc775434185fb45008df33ad29c211e08385b5cedc4ba1`

## Commands and retained state

Static/unit/UI gates:

```sh
cd portal/federation-api
.venv/bin/ruff check .
.venv/bin/pytest -q

cd ../federation-web
npm run build
npm run test:e2e
npm audit --omit=dev --json

cd ../..
tests/federation/p6-static.sh
tests/federation/static.sh
```

The standalone API finished with Ruff clean and 44 passing tests. The web
production build and all five Playwright scenarios passed. The production npm
audit reported zero vulnerabilities after the Vite/PostCSS/esbuild refresh.

Live gate:

```sh
make federation-portal
make federation-acceptance-p6
```

The final live command printed:

```text
PASS P6 guided portal: portal Git actions + four-app reconciliation + revision-bound live evidence showed 503 -> 403 -> 200 -> sibling 403 -> revoke 403; final state is secure revoked
```

The five Kind clusters and P1–P5 target state remain retained for P7. No legacy
ambient resource was changed. Full reset, teardown, inventory parity, rotation,
restart, and upgrade/canary proof remain P7 gates.

## Boundary decision

**ACCEPT.** The bounded hostile re-review independently froze source
`c89c19b002c0bb7aaefd607da9e412f0c5f4fabb` and live runtime
`6bfaa197eb43e55aba5639cc0fb61d7915866e75`, closed all four prior blockers,
rechecked the final secure revoked state, legacy byte boundary, Git-only
mutation path, RBAC/key boundaries, API/UI/static gates, and found no remaining
actionable P6 issue. P7 must not weaken any accepted P1–P6 invariant.
