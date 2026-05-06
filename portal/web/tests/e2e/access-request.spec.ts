import { expect, test } from "@playwright/test";

test("submits and approves checkout to pricing access", async ({ page }) => {
  const runId = Date.now();
  const justification = `Phase 9 zero-trust demo ${runId}`;
  const requestPath = `/whoami-${runId}`;

  await page.goto("/");
  await page.getByLabel("Acting as").selectOption("team-pricing");
  await page.getByRole("button", { name: /access requests/i }).click();

  await expect(page.getByRole("heading", { name: "Access Requests" })).toBeVisible();
  await page.getByLabel("Caller app").selectOption({ label: "checkout (east)" });
  await page.getByLabel("Callee app").selectOption({ label: "pricing (east)" });
  await page.getByRole("spinbutton", { name: "Port", exact: true }).fill("8080");
  await page.getByRole("textbox", { name: "Path", exact: true }).fill(requestPath);
  await page.getByRole("textbox", { name: "Justification", exact: true }).fill(justification);

  await page.getByTestId("submit-access-request").click();

  const row = page.getByTestId("request-row").filter({ hasText: justification }).first();
  await expect(row).toContainText("PENDING");
  await row.getByRole("textbox", { name: /decision comment/i }).fill("Approved for Phase 9 demo");
  await row.getByRole("button", { name: "Approve" }).click();

  await expect(row).toContainText("APPROVED", { timeout: 30_000 });
});
