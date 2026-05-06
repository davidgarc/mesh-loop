import { defineConfig, devices } from "@playwright/test";

export default defineConfig({
  testDir: "./tests/e2e",
  timeout: 120_000,
  workers: 1,
  expect: {
    timeout: 15_000,
  },
  use: {
    baseURL: process.env.PORTAL_BASE_URL ?? "http://127.0.0.1:23000",
    trace: "on-first-retry",
  },
  projects: [
    {
      name: "chromium",
      use: { ...devices["Desktop Chrome"] },
    },
  ],
});
