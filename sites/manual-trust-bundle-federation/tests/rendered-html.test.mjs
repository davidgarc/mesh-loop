import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

async function render() {
  const workerUrl = new URL("../dist/server/index.js", import.meta.url);
  workerUrl.searchParams.set("test", `${process.pid}-${Date.now()}`);
  const { default: worker } = await import(workerUrl.href);

  return worker.fetch(
    new Request("http://localhost/", {
      headers: { accept: "text/html" },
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

test("server-renders the one-route architecture guide wrapper", async () => {
  const response = await render();
  assert.equal(response.status, 200);
  assert.match(response.headers.get("content-type") ?? "", /^text\/html\b/i);

  const html = await response.text();
  assert.match(
    html,
    /<title>Mesh Loop — Manual Trust-Bundle Federation Architecture<\/title>/i,
  );
  assert.match(html, /<iframe[^>]+src="\/guide\.html"/i);
  assert.match(
    html,
    /<iframe[^>]+title="Mesh Loop manual trust-bundle federation architecture guide"/i,
  );
  assert.doesNotMatch(html, /codex-preview|react-loading-skeleton/i);
});

test("copies the canonical standalone guide byte-for-byte", async () => {
  const [canonical, generated] = await Promise.all([
    readFile(
      new URL(
        "../../../docs/manual-trust-bundle-federation.html",
        import.meta.url,
      ),
    ),
    readFile(new URL("../public/guide.html", import.meta.url)),
  ]);

  assert.deepEqual(generated, canonical);
});
