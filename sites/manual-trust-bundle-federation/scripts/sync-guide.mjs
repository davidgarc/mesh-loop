import { copyFile, mkdir, readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";

const source = new URL(
  "../../../docs/manual-trust-bundle-federation.html",
  import.meta.url,
);
const outputDirectory = new URL("../public/", import.meta.url);
const output = new URL("guide.html", outputDirectory);

await readFile(source);
await mkdir(fileURLToPath(outputDirectory), { recursive: true });
await copyFile(source, output);
