import { expect, test, type Page } from "@playwright/test";

// All backend state is mocked; the suite never contacts or mutates a live mesh.

import type { FederationState } from "../../src/types";

const revision = "a5664f833387005e981b1e40fcdd63a0364f48b7";
const now = "2026-08-04T13:15:00Z";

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
    },
  ],
  desired: { available: true, revision, observedAt: now },
  reconciliation: {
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
  },
  effective: {
    available: true,
    current: true,
    stale: false,
    reason: null,
    evidenceRevision: "evidence-20260804-131500",
    desiredRevision: revision,
    observedAt: now,
    expiresAt: "2026-08-04T13:30:00Z",
    domains: [],
    trustRelationships: [],
    grants: [],
    probes: [
      probe("r07-no-bundle", 503),
      probe("r08-trust-bound", 403),
      probe("r09-exact-grant", 200, "spiffe://b01.mesh.local/ns/checkout/sa/checkout"),
      probe("r10-sibling-identity", 403, "spiffe://b01.mesh.local/ns/checkout/sa/sibling"),
      probe("r14-revoked", 403, "spiffe://b01.mesh.local/ns/checkout/sa/checkout"),
    ],
  },
};

function probe(id: string, httpStatus: number, observedPrincipal: string | null = null) {
  return {
    id,
    result: "passed",
    httpStatus,
    observedPrincipal,
    sourceCluster: "b01-a",
    destinationCluster: "b02-a",
  };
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

  for (const value of ["observed 503 · Verified", "observed 403 · Verified", "observed 200 · Verified"]) {
    await expect(page.getByText(value).first()).toBeVisible();
  }
  await expect(page.getByRole("heading", { name: "Evidence here cannot change the mesh." })).toBeVisible();
  await expect(page.getByRole("button", { name: /trust|grant|revoke/i })).toHaveCount(0);
  expect(mutationRequests).toEqual([]);
});

test("marks revision-mismatched effective evidence stale", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  const staleState = {
    ...baseState,
    effective: {
      ...baseState.effective,
      current: false,
      stale: true,
      reason: "Effective snapshot is bound to an older desired revision.",
      desiredRevision: "older-revision",
    },
  };
  await openEvidence(page, staleState);

  await expect(page.getByText("Pending or stale evidence")).toBeVisible();
  await expect(page.getByText("Effective snapshot is bound to an older desired revision.")).toBeVisible();
  await expect(page.getByText("observed 200 · Stale")).toBeVisible();
  const viewport = await page.locator("html").evaluate((element) => ({
    clientWidth: element.clientWidth,
    scrollWidth: element.scrollWidth,
  }));
  expect(viewport.scrollWidth).toBeLessThanOrEqual(viewport.clientWidth + 1);
});

test("keeps missing evidence pending and surfaces an explicit probe failure", async ({ page }) => {
  const partialState = {
    ...baseState,
    effective: {
      ...baseState.effective,
      probes: [
        { ...probe("r07-no-bundle", 502), result: "failed" },
        probe("r08-trust-bound", 403),
      ],
    },
  };
  await openEvidence(page, partialState);

  await expect(page.getByText("observed 502 · Failed")).toBeVisible();
  await expect(page.getByText("observed — · Pending").first()).toBeVisible();
});
