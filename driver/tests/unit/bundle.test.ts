// driver/tests/unit/bundle.test.ts

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { runInNewContext } from "node:vm";
import { EXPORT_NAMES } from "../../src/exports";
import { buildBundle, composeBundle, readManifestVersion } from "../../tooling/bundle";

type Registered = Map<string, (...args: unknown[]) => unknown>;

function runBundle(code: string, nodeVersion: string): { registered: Registered; bodyRan: boolean; errors: unknown[] } {
  const registered: Registered = new Map();
  const errors: unknown[] = [];
  const sandbox = {
    process: { versions: { node: nodeVersion } },
    exports: (name: string, handler: (...args: unknown[]) => unknown) => registered.set(name, handler),
    console: { error: (...args: unknown[]) => errors.push(args) },
    bodyRan: false,
  };
  runInNewContext(code, sandbox);
  return { registered, bodyRan: sandbox.bodyRan, errors };
}

const BODY = "globalThis.bodyRan = true;";

describe("readManifestVersion", () => {
  test("reads the version line of fxmanifest.lua", () => {
    const manifest = "fx_version 'cerulean'\nname 'orvexorm'\nversion '2.0.0-dev'\nauthor 'Orvex'\n";
    expect(readManifestVersion(manifest)).toBe("2.0.0-dev");
  });

  test("ignores a commented-out version line", () => {
    const manifest = "-- version '0.0.1'\nversion '1.3.0'\n";
    expect(readManifestVersion(manifest)).toBe("1.3.0");
  });

  test("fails when the manifest has no version", () => {
    expect(() => readManifestVersion("fx_version 'cerulean'\n")).toThrow("version");
  });

  test("fails on a version with unexpected characters", () => {
    expect(() => readManifestVersion("version '1.0\"; evil()'\n")).toThrow("version");
  });
});

describe("composeBundle", () => {
  const bundle = composeBundle({ body: BODY, version: "2.0.0-dev", exportNames: ["ping", "info"] });

  test("states the version in the header", () => {
    expect(bundle.split("\n")[0]).toContain("2.0.0-dev");
  });

  test("runs the bundle body on Node 22", () => {
    const run = runBundle(bundle, "22.12.0");
    expect(run.bodyRan).toBe(true);
    expect(run.registered.size).toBe(0);
  });

  test("runs the bundle body on a later Node major", () => {
    expect(runBundle(bundle, "24.1.0").bodyRan).toBe(true);
  });

  test("on Node 20, registers every export as RUNTIME_UNSUPPORTED and stops", () => {
    const run = runBundle(bundle, "20.11.1");

    expect(run.bodyRan).toBe(false);
    expect([...run.registered.keys()]).toEqual(["ping", "info"]);
    for (const handler of run.registered.values()) {
      expect(handler()).toMatchObject({
        ok: false,
        error: { code: "RUNTIME_UNSUPPORTED", retryable: false },
      });
    }
    expect(run.errors.length).toBe(1);
  });

  test("names the required and the found Node versions in the error", () => {
    const run = runBundle(bundle, "20.11.1");
    const envelope = run.registered.get("ping")?.() as { error: { message: string } };
    expect(envelope.error.message).toContain("22");
    expect(envelope.error.message).toContain("20.11.1");
  });

  test("treats an unknown runtime version as unsupported", () => {
    expect(runBundle(bundle, "").bodyRan).toBe(false);
  });

  test("keeps the guard ES5: no let, const, arrow or template literal", () => {
    const guard = bundle.slice(0, bundle.indexOf(BODY));
    expect(guard).not.toMatch(/\b(let|const)\s|=>|`/);
  });
});

// ─── The real bundle, built from src/ ───

const DRIVER_DIR = resolve(__dirname, "../..");
const MANIFEST_FILE = resolve(DRIVER_DIR, "../fxmanifest.lua");
const BUILD_TIMEOUT_MS = 30_000;

type Envelope = { ok: boolean; value?: unknown; error?: { code: string } };

/** Node built-ins only: the bundle must not require any package (no mysql2, no pg). */
const requireBuiltin = (id: string): unknown => {
  if (!id.startsWith("node:")) throw new Error(`bundle requires a non built-in module: ${id}`);
  return createRequire(__filename)(id);
};

/** Runs the bundle with the FiveM natives the driver calls, as FXServer's Node runtime would. */
const events: string[] = [];
const stopHandlers: Array<(resource: string) => void> = [];
/** What GetInvokingResource answers: a consumer calling the exports; null for an event FXServer raises. */
let invokingResource: string | null = "consumer";

function runRealBundle(code: string, nodeVersion: string, convars: Record<string, string> = {}): Registered {
  const registered: Registered = new Map();
  const sandbox = {
    process: { versions: { node: nodeVersion } },
    require: requireBuiltin,
    console: { error: () => undefined, warn: () => undefined },
    exports: (name: string, handler: (...args: unknown[]) => unknown) => registered.set(name, handler),
    GetConvar: (name: string, fallback: string) => convars[name] ?? fallback,
    GetCurrentResourceName: () => "orvexorm",
    GetInvokingResource: () => invokingResource,
    GetResourcePath: () => "/resources/orvexorm",
    ScheduleResourceTick: () => undefined,
    RegisterCommand: (name: string) => events.push(`command:${name}`),
    on: (event: string, handler: (resource: string) => void) => {
      events.push(event);
      if (event === "onResourceStop") stopHandlers.push(handler);
    },
    setTimeout,
    clearTimeout,
    setInterval,
    clearInterval,
    setImmediate,
    performance,
    Buffer,
    Intl,
    AbortController,
    AbortSignal,
    TextDecoder,
    TextEncoder,
  };
  runInNewContext(code, sandbox);
  return registered;
}

describe("buildBundle", () => {
  let workDir = "";
  let built = "";
  let version = "";

  beforeAll(async () => {
    workDir = await mkdtemp(join(tmpdir(), "orvex-bundle-"));
    const outFile = join(workDir, "first.js");
    version = await buildBundle({
      driverDir: DRIVER_DIR,
      outFile,
      manifestFile: MANIFEST_FILE,
      exportNames: EXPORT_NAMES,
    });
    built = await readFile(outFile, "utf8");
  }, BUILD_TIMEOUT_MS);

  afterAll(async () => {
    await rm(workDir, { recursive: true, force: true });
  });

  test(
    "a failed build names the cause, not just that it failed",
    async () => {
      const brokenDir = join(workDir, "broken");
      await mkdir(join(brokenDir, "src"), { recursive: true });
      await writeFile(join(brokenDir, "src", "index.ts"), 'import { gone } from "./missing-module";\ngone();\n');
      const outFile = join(workDir, "broken.js");
      const build = buildBundle({ driverDir: brokenDir, outFile, manifestFile: MANIFEST_FILE, exportNames: [] });
      await expect(build).rejects.toThrow("missing-module");
    },
    BUILD_TIMEOUT_MS,
  );

  test(
    "builds the same bytes twice",
    async () => {
      const outFile = join(workDir, "second.js");
      await buildBundle({ driverDir: DRIVER_DIR, outFile, manifestFile: MANIFEST_FILE, exportNames: EXPORT_NAMES });
      expect(await readFile(outFile, "utf8")).toBe(built);
    },
    BUILD_TIMEOUT_MS,
  );

  test("on Node 22, registers every export; without a convar they answer envelopes, never a throw", async () => {
    const registered = runRealBundle(built, "22.12.0");

    expect([...registered.keys()]).toEqual([
      "query",
      "batch",
      "begin",
      "sessionQuery",
      "commit",
      "rollback",
      "info",
      "stats",
      "ping",
      "randomBytes",
      "queryLog",
    ]);
    expect(await registered.get("ping")?.()).toMatchObject({ ok: false, error: { code: "CONFIG_MISSING" } });
    // randomBytes is pure node:crypto: it answers without a connection string (the nonce pool
    // is primed before the database is ready).
    expect(await registered.get("randomBytes")?.(16)).toMatchObject({
      ok: true,
      value: expect.stringMatching(/^[0-9a-f]{32}$/),
    });
    expect(await registered.get("begin")?.()).toMatchObject({ ok: false, error: { code: "CONFIG_MISSING" } });
    expect(await registered.get("query")?.("SELECT 1", [], 0)).toMatchObject({
      ok: false,
      error: { code: "CONFIG_MISSING" },
    });
    const info = (await registered.get("info")?.()) as Envelope;
    expect(info).toMatchObject({ ok: true, value: { version, ready: false } });
    expect(await registered.get("stats")?.()).toMatchObject({ ok: true, value: { pool: null } });
  });

  test("on Node 22, listens to onResourceStop for the synchronous shutdown", () => {
    events.length = 0;
    runRealBundle(built, "22.12.0");
    expect(events).toContain("onResourceStop");
    expect(events).toContain("command:orvexorm");
  });

  test("on Node 22, reads the connection string convar at load", async () => {
    // Port 1: the warm-up connection is refused at once, nothing listens there.
    const registered = runRealBundle(built, "22.12.0", {
      orvex_connection_string: "postgres://app@localhost:1/game",
      gamename: "rdr3",
    });
    expect(await registered.get("info")?.()).toMatchObject({ ok: true, value: { dialect: "postgres", game: "rdr3" } });
    // The real stop has no invoking resource: one raised by "consumer" would be ignored.
    invokingResource = null;
    try {
      for (const stop of stopHandlers.splice(0)) stop("orvexorm");
    } finally {
      invokingResource = "consumer";
    }
    expect(await registered.get("stats")?.()).toMatchObject({ ok: true, value: { pool: { closed: true } } });
  });

  test("on Node 20, every export answers RUNTIME_UNSUPPORTED", async () => {
    const registered = runRealBundle(built, "20.11.1");

    expect([...registered.keys()]).toEqual([...EXPORT_NAMES]);
    for (const handler of registered.values()) {
      expect(handler()).toMatchObject({ ok: false, error: { code: "RUNTIME_UNSUPPORTED" } });
    }
  });
});
