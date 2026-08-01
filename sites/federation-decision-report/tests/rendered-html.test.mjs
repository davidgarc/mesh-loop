import assert from "node:assert/strict";
import { access, readFile } from "node:fs/promises";
import test from "node:test";

async function render() {
  const workerUrl = new URL("../dist/server/index.js", import.meta.url);
  workerUrl.searchParams.set("test", `${process.pid}-${Date.now()}`);
  const { default: worker } = await import(workerUrl.href);

  return worker.fetch(
    new Request("https://decision.example/", {
      headers: {
        accept: "text/html",
        host: "decision.example",
        "x-forwarded-host": "decision.example",
        "x-forwarded-proto": "https",
      },
    }),
    {
      ASSETS: {
        fetch: async () => new Response("Not found", { status: 404 }),
      },
    },
    {
      waitUntil() {},
      passThroughOnException() {},
    },
  );
}

test("server-renders the complete standalone decision report", async () => {
  const response = await render();
  assert.equal(response.status, 200);
  assert.match(response.headers.get("content-type") ?? "", /^text\/html\b/i);

  const html = await response.text();
  assert.match(html, /<title>Mesh Loop Federation Decision<\/title>/i);
  assert.match(html, /Keep the meshes separate/);
  assert.match(html, /Three spikes\. One viable boundary\./);
  assert.match(html, /What must B02 authorize\?/);
  assert.match(html, /Independent roots, direct ambient/);
  assert.match(html, /Explicit gateway federation/);
  assert.match(html, /Shared root, distinct trust domains/);
  assert.match(html, /34\/34/);
  assert.match(html, /id="comparison"/);
  assert.match(html, /<table>/);
  assert.match(html, /id="decision"/);
  assert.match(html, /id="evidence"/);
  assert.match(html, /href="#spikes"/);
  assert.match(html, /href="#decision"/);
  assert.match(html, /https:\/\/spiffe\.io\/docs\/latest\/spiffe-specs\/spiffe_federation\//);
  assert.match(html, /https:\/\/decision\.example\/og\.png/);
  assert.doesNotMatch(html, /codex-preview|Your site is taking shape|react-loading-skeleton/i);
});

test("keeps the report accessible and phone-friendly", async () => {
  const [page, layout, css, packageJson] = await Promise.all([
    readFile(new URL("../app/page.tsx", import.meta.url), "utf8"),
    readFile(new URL("../app/layout.tsx", import.meta.url), "utf8"),
    readFile(new URL("../app/globals.css", import.meta.url), "utf8"),
    readFile(new URL("../package.json", import.meta.url), "utf8"),
  ]);

  assert.match(page, /className="skip-link"/);
  assert.match(page, /<main id="main">/);
  assert.match(page, /aria-label="Report sections"/);
  assert.match(page, /tabIndex=\{0\}/);
  assert.match(page, /role="region"/);
  assert.match(page, /<details>/);
  assert.match(layout, /<html lang="en">/);
  assert.match(layout, /x-forwarded-host/);
  assert.match(css, /@media \(max-width: 700px\)/);
  assert.match(css, /overflow-x: auto/);
  assert.match(css, /prefers-reduced-motion: reduce/);
  assert.match(css, /:focus-visible/);
  assert.doesNotMatch(packageJson, /react-loading-skeleton/);

  await assert.rejects(access(new URL("../app/_sites-preview", import.meta.url)));
  await access(new URL("../public/og.png", import.meta.url));
});
