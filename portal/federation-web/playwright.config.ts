import { defineConfig, devices } from "@playwright/test";

export default defineConfig({
  testDir: "./tests/e2e",
  timeout: 60_000,
  workers: 1,
  expect: { timeout: 10_000 },
  webServer: {
    command: "npm run preview -- --port 23001 --strictPort",
    url: "http://127.0.0.1:23001",
    reuseExistingServer: true,
    timeout: 30_000,
  },
  use: {
    baseURL: process.env.FEDERATION_WEB_BASE_URL ?? "http://127.0.0.1:23001",
    trace: "on-first-retry",
  },
  projects: [{ name: "chromium", use: { ...devices["Desktop Chrome"] } }],
});
