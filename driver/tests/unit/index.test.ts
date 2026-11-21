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
  test("registers exactly the J0 exports, synchronously at load", () => {
    expect([...shim.registered.keys()].sort()).toEqual(["info", "ping"]);
    expect([...EXPORT_NAMES].sort()).toEqual(["info", "ping"]);
  });

  test("ping answers with a zero latency", () => {
    expect(callExport("ping")).toEqual({ ok: true, value: { latencyMs: 0 } });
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
    });
  });
});
