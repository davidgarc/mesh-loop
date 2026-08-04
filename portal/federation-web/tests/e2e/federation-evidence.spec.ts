import { expect, test, type Page } from "@playwright/test";

// All backend state is mocked; the suite never contacts or mutates a live mesh.

import type { FederationProbe, FederationState } from "../../src/types";

const revision = "a5664f833387005e981b1e40fcdd63a0364f48b7";
const now = "2026-08-04T13:15:00Z";
const evidenceRevision = `p6-revoked-${revision.slice(0, 12)}`;
const stageRevisions: Record<string, string> = {
  trustless: "1".repeat(40),
  "trust-only": "2".repeat(40),
  "exact-grant": "3".repeat(40),
  "sibling-denied": "3".repeat(40),
  revoked: revision,
};
const checkoutPrincipal = "spiffe://b01.mesh.local/ns/checkout/sa/checkout";
const siblingPrincipal = "spiffe://b01.mesh.local/ns/checkout/sa/checkout-sibling";
const routes = [
  ["b01-a", "b02-a"],
  ["b01-a", "b02-b"],
  ["b01-b", "b02-a"],
  ["b01-b", "b02-b"],
] as const;

const baseState: FederationState = {
  topologyRevision: "topology-v6",
  observedAt: now,
  domains: [
    {
      id: "b01",
      displayName: "Business 01",
      trustDomain: "b01.mesh.local",
      clusters: ["b01-a", "b01-b"],
      owner: "team-commerce",
    },
    {
      id: "b02",
      displayName: "Business 02",
      trustDomain: "b02.mesh.local",
      clusters: ["b02-a", "b02-b"],
      owner: "team-pricing",
    },
  ],
  workloads: [
    {
      id: "b01-checkout",
      domainId: "b01",
      name: "checkout",
      namespace: "checkout",
      serviceAccount: "checkout",
      spiffeId: "spiffe://b01.mesh.local/ns/checkout/sa/checkout",
      clusters: ["b01-a", "b01-b"],
      owner: "team-commerce",
      serviceHosts: ["checkout.checkout.svc.cluster.local"],
    },
    {
      id: "b02-pricing",
      domainId: "b02",
      name: "pricing",
      namespace: "pricing",
      serviceAccount: "pricing",
      spiffeId: "spiffe://b02.mesh.local/ns/pricing/sa/pricing",
      clusters: ["b02-a", "b02-b"],
      owner: "team-pricing",
      serviceHosts: ["pricing.pricing.svc.cluster.local"],
    },
  ],
  trustRelationships: [
    {
      id: "b02-trusts-b01",
      validatorDomainId: "b02",
      subjectDomainId: "b01",
      owner: "team-platform",
      runtimePaths: ["federation/trust/b02-b01.yaml"],
      desiredBound: true,
      desiredState: "PRESENT",
    },
  ],
  grants: [
    {
      id: "b01-checkout-to-b02-pricing",
      sourceWorkloadId: "b01-checkout",
      destinationWorkloadId: "b02-pricing",
      principal: "spiffe://b01.mesh.local/ns/checkout/sa/checkout",
      destinationSelector: { app: "pricing" },
      owner: "team-pricing",
      runtimePaths: ["federation/grants/checkout-pricing.yaml"],
      desiredPresent: false,
      desiredState: "ABSENT",
    },
  ],
  desired: { available: true, revision, observedAt: now, error: null },
  reconciliation: {
    available: true,
    desiredRevision: revision,
    reconciled: true,
    observedAt: now,
    applications: [
      {
        name: "federation-b02",
        cluster: "b02-a",
        revision,
        syncStatus: "Synced",
        healthStatus: "Healthy",
        matchesDesiredRevision: true,
      },
    ],
    error: null,
  },
  effective: {
    available: true,
    current: true,
    stale: false,
    reason: "CURRENT",
    evidenceRevision,
    desiredRevision: revision,
    observedAt: now,
    expiresAt: "2026-08-04T13:30:00Z",
    domains: [],
    trustRelationships: [],
    grants: [],
    probes: [
      ...stageProbes("trustless", "FAILED", 503, null),
      ...stageProbes("trust-only", "DENIED", 403, checkoutPrincipal),
      ...stageProbes("exact-grant", "ALLOWED", 200, checkoutPrincipal),
      ...stageProbes("sibling-denied", "DENIED", 403, siblingPrincipal),
      ...stageProbes("revoked", "DENIED", 403, checkoutPrincipal),
    ],
    error: null,
  },
};

function stageProbes(
  stage: string,
  result: FederationProbe["result"],
  httpStatus: number,
  observedPrincipal: string | null,
): FederationProbe[] {
  const desiredRevision = stageRevisions[stage];
  const failureDetails: Record<string, string | null> = {
    trustless: "CERTIFICATE_VERIFY_FAILED; B02 app unchanged",
    "trust-only": "B02 RBAC default-deny; app unchanged",
    "exact-grant": null,
    "sibling-denied": "B02 RBAC denied sibling identity",
    revoked: "principal absent from B02 listeners; B02 RBAC denied",
  };
  return routes.map(([sourceCluster, destinationCluster]) => ({
    id: `${stage}-${sourceCluster}-${destinationCluster}`,
    desiredRevision,
    evidenceRevision: `p6-${stage}-${sourceCluster}-${destinationCluster}-${desiredRevision.slice(0, 12)}`,
    result,
    httpStatus,
    observedPrincipal,
    sourceCluster,
    destinationCluster,
    destinationMarker: httpStatus === 200 ? destinationCluster : null,
    failureDetail: failureDetails[stage],
  }));
}

async function openEvidence(page: Page, state: FederationState): Promise<void> {
  await page.route("**/api/federation/state", (route) => route.fulfill({ json: state }));
  await page.goto("/");
}

test("renders revision-bound B01 to B02 effective evidence without mutation controls", async ({
  page,
}) => {
  const mutationRequests: string[] = [];
  page.on("request", (request) => {
    if (request.url().includes("/federation/actions/")) mutationRequests.push(request.url());
  });

  await openEvidence(page, baseState);

  await expect(page.getByRole("heading", { name: "Federation evidence" })).toBeVisible();
  await expect(page.getByText("spiffe://b01.mesh.local/ns/checkout/sa/checkout")).toBeVisible();
  await expect(page.getByText("spiffe://b02.mesh.local/ns/pricing/sa/pricing")).toBeVisible();
  await expect(page.getByRole("heading", { name: "Desired" })).toBeVisible();
  await expect(page.getByRole("heading", { name: "Reconciled" })).toBeVisible();
  await expect(page.getByRole("heading", { name: "Effective" })).toBeVisible();
  await expect(page.getByText("Control-plane only — not traffic proof")).toBeVisible();
  await expect(page.getByText("Evidence bound to current intent")).toBeVisible();
  await expect(page.getByText("503 → 403 → 200 → 403 → 403")).toBeVisible();

  for (const value of [
    "observed 4 × FAILED / 503 · Verified",
    "observed 4 × DENIED / 403 · Verified",
    "observed 4 × ALLOWED / 200 · Verified",
  ]) {
    await expect(page.getByText(value).first()).toBeVisible();
  }
  await expect(page.getByRole("heading", { name: "Evidence here cannot change the mesh." })).toBeVisible();
  await expect(page.getByRole("button", { name: /trust|grant|revoke/i })).toHaveCount(0);
  expect(mutationRequests).toEqual([]);
});

test("marks revision-mismatched effective evidence stale", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  const staleState: FederationState = {
    ...baseState,
    effective: {
      ...baseState.effective,
      current: false,
      stale: true,
      reason: "STALE",
      desiredRevision: "older-revision",
      error: "Effective snapshot is bound to an older desired revision.",
    },
  };
  await openEvidence(page, staleState);

  await expect(page.getByText("Pending or stale evidence")).toBeVisible();
  await expect(page.getByText("Effective snapshot is bound to an older desired revision.")).toBeVisible();
  await expect(page.getByText("observed stale evidence · Stale").first()).toBeVisible();
  const viewport = await page.locator("html").evaluate((element) => ({
    clientWidth: element.clientWidth,
    scrollWidth: element.scrollWidth,
  }));
  expect(viewport.scrollWidth).toBeLessThanOrEqual(viewport.clientWidth + 1);
});

test("fails a stage and the effective rollup when one route has the wrong outcome", async ({ page }) => {
  const badState: FederationState = {
    ...baseState,
    effective: {
      ...baseState.effective,
      probes: baseState.effective.probes.map((probe) =>
        probe.id === "sibling-denied-b01-b-b02-b"
          ? { ...probe, result: "ALLOWED", httpStatus: 200 }
          : probe,
      ),
    },
  };
  await openEvidence(page, badState);

  await expect(page.getByTestId("stage-sibling-denied")).toContainText(
    "observed 3/4 matched · Failed",
  );
  await expect(
    page.locator(".federation-state").filter({
      has: page.getByRole("heading", { name: "Effective" }),
    }),
  ).toContainText("Failed");
});

test("fails the effective rollup when historical stages reuse the terminal revision", async ({
  page,
}) => {
  const badState: FederationState = {
    ...baseState,
    effective: {
      ...baseState.effective,
      probes: baseState.effective.probes.map((probe) =>
        probe.id.startsWith("trustless-")
          ? {
              ...probe,
              desiredRevision: revision,
              evidenceRevision: `p6-${probe.id}-${revision.slice(0, 12)}`,
            }
          : probe,
      ),
    },
  };
  await openEvidence(page, badState);

  await expect(page.getByTestId("stage-trustless")).toContainText("Verified");
  await expect(
    page.locator(".federation-state").filter({
      has: page.getByRole("heading", { name: "Effective" }),
    }),
  ).toContainText("Failed");
});

test("keeps a stage and the effective rollup pending when one route is missing", async ({ page }) => {
  const missingState: FederationState = {
    ...baseState,
    effective: {
      ...baseState.effective,
      probes: baseState.effective.probes.filter(
        (probe) => probe.id !== "exact-grant-b01-b-b02-a",
      ),
    },
  };
  await openEvidence(page, missingState);

  await expect(page.getByTestId("stage-exact-grant")).toContainText(
    "observed 3/4 matched · Pending",
  );
  await expect(
    page.locator(".federation-state").filter({
      has: page.getByRole("heading", { name: "Effective" }),
    }),
  ).toContainText("Pending");
});
