// driver/tests/unit/index.test.ts

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { EXPORT_NAMES } from "../../src/exports";
import { type FiveMShim, installFiveMShim } from "../support/fivem-shim";

let shim: FiveMShim;

beforeAll(async () => {
  shim = installFiveMShim();
  await import("../../src/index.ts");
});

afterAll(() => {
  shim.uninstall();
});

function callExport(name: string): unknown {
  const handler = shim.registered.get(name);
  if (!handler) throw new Error(`export ${name} is not registered`);
  return handler();
}

describe("index", () => {
  test("registers exactly the J4 exports, synchronously at load", () => {
    expect([...shim.registered.keys()].sort()).toEqual(["batch", "info", "ping", "query", "stats"]);
    expect([...EXPORT_NAMES].sort()).toEqual(["batch", "info", "ping", "query", "stats"]);
  });

  test("without a connection string, ping answers CONFIG_MISSING (ADR 0004: on every call)", async () => {
    expect(await callExport("ping")).toMatchObject({ ok: false, error: { code: "CONFIG_MISSING" } });
  });

  test("registers an onResourceStop handler", () => {
    expect(shim.eventHandlers.has("onResourceStop")).toBe(true);
  });

  test("info reports the version and a driver that is not connected yet (no convar set)", () => {
    const envelope = callExport("info") as { ok: true; value: Record<string, unknown> };

    expect(envelope.ok).toBe(true);
    expect(typeof envelope.value.version).toBe("string");
    expect(envelope.value).toEqual({
      version: envelope.value.version,
      dialect: null,
      flavor: null,
      serverVersion: null,
      ready: false,
      tls: null,
      limits: null,
    });
  });
});
