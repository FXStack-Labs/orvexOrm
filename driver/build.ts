// driver/build.ts
// bun run build → ../dist/orvex-driver.js (CommonJS, Node 22, non-minified, committed: ADR 0005).

import { mkdir, readFile } from "node:fs/promises";
import { join, resolve } from "node:path";
import { EXPORT_NAMES } from "./src/exports";
import { buildBundle } from "./tooling/bundle";
import { bunVersionWarning } from "./tooling/toolchain";

const DRIVER_DIR = __dirname;
const REPO_DIR = resolve(DRIVER_DIR, "..");
const DIST_DIR = join(REPO_DIR, "dist");

async function main(): Promise<void> {
  // Bun writes module path comments relative to the cwd: pin it for a reproducible bundle.
  process.chdir(DRIVER_DIR);
  const { packageManager } = JSON.parse(await readFile(join(DRIVER_DIR, "package.json"), "utf8")) as {
    packageManager?: string;
  };
  const warning = bunVersionWarning(packageManager, Bun.version);
  if (warning !== null) process.stderr.write(`${warning}\n`);
  await mkdir(DIST_DIR, { recursive: true });
  const version = await buildBundle({
    driverDir: DRIVER_DIR,
    outFile: join(DIST_DIR, "orvex-driver.js"),
    manifestFile: join(REPO_DIR, "fxmanifest.lua"),
    exportNames: EXPORT_NAMES,
  });
  process.stdout.write(`[OrvexORM] built dist/orvex-driver.js (${version})\n`);
}

main().catch((error: unknown) => {
  process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
  process.exit(1);
});
