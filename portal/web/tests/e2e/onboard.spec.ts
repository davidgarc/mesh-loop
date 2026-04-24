import { expect, test } from "@playwright/test";

test("onboards an app from the portal UI and sees it running", async ({ page }) => {
  await page.goto("/");

  await expect(page.getByRole("heading", { name: /onboard apps/i })).toBeVisible();
  await page.getByLabel("Acting as").selectOption("team-commerce");

  await page.getByRole("textbox", { name: "Name", exact: true }).fill("phase08-ui");
  await page.getByRole("textbox", { name: "Owner", exact: true }).fill("team-commerce");
  await page.getByRole("textbox", { name: "Namespace", exact: true }).fill("phase08-ui");
  await page.getByRole("combobox", { name: "Cluster", exact: true }).selectOption("east");
  await page.getByRole("textbox", { name: "Image", exact: true }).fill("mesh-loop/pricing:0.1.0");
  await page.getByRole("spinbutton", { name: "Port", exact: true }).fill("8080");
  await page.getByRole("spinbutton", { name: "Replicas", exact: true }).fill("1");

  await page.getByTestId("submit-app").click();

  await expect(page.getByText("apps/east/phase08-ui/app.yaml", { exact: true }).first()).toBeVisible();
  await expect(page.getByText("istio.io/dataplane-mode: ambient")).toBeVisible();
  await expect(page.getByTestId("sync-status")).toContainText("Running", { timeout: 90_000 });

  await page.getByRole("button", { name: /catalog/i }).click();
  await expect(page.getByTestId("catalog-list")).toContainText("phase08-ui");
});
