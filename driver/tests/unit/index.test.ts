// driver/tests/unit/index.test.ts

import { afterAll, beforeAll, describe, expect, spyOn, test } from "bun:test";
import { Driver } from "../../src/driver";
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
  test("registers exactly the J4 and J10 exports, synchronously at load", () => {
    const names = [
      "batch",
      "begin",
      "commit",
      "info",
      "ping",
      "query",
      "queryLog",
      "randomBytes",
      "rollback",
      "sessionQuery",
      "stats",
    ];
    expect([...shim.registered.keys()].sort()).toEqual(names);
    expect([...EXPORT_NAMES].sort() as string[]).toEqual(names);
  });

  test("without a connection string, ping answers CONFIG_MISSING (ADR 0004: on every call)", async () => {
    expect(await callExport("ping")).toMatchObject({ ok: false, error: { code: "CONFIG_MISSING" } });
  });

  test("registers the restricted console command orvexorm (A-19)", () => {
    const command = shim.commands.get("orvexorm");
    expect(command?.restricted).toBe(true);
  });

  test("orvexorm reset prints to the console and names the invoking resource (G2 review)", () => {
    const command = shim.commands.get("orvexorm");
    const warn = spyOn(console, "warn").mockImplementation(() => undefined);
    shim.setInvokingResource("rogue-resource");
    try {
      command?.handler(0, ["reset"], "orvexorm reset");
      expect(warn).toHaveBeenCalledTimes(1);
      expect(String(warn.mock.calls[0]?.[0])).toContain("reset (by resource rogue-resource)");
    } finally {
      shim.setInvokingResource(null);
      warn.mockRestore();
    }
  });

  test("registers an onResourceStop handler", () => {
    expect(shim.eventHandlers.has("onResourceStop")).toBe(true);
  });

  test("logs the txAdmin shutdown announcement from monitor only", () => {
    const warn = spyOn(console, "warn").mockImplementation(() => undefined);
    try {
      shim.setInvokingResource("evil");
      shim.emit("txAdmin:events:serverShuttingDown", { delay: 5000 });
      expect(warn).not.toHaveBeenCalled();
      shim.setInvokingResource("monitor");
      shim.emit("txAdmin:events:serverShuttingDown", { delay: 5000 });
      expect(warn).toHaveBeenCalledTimes(1);
      expect(String(warn.mock.calls[0]?.[0])).toStartWith(
        "[OrvexORM] txAdmin announced the server shutdown in 5000 ms",
      );
    } finally {
      shim.setInvokingResource(null);
      warn.mockRestore();
    }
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
      game: "gta5",
    });
  });
});

describe("index: resource stops", () => {
  test("the stop of another resource releases its sessions, not the driver", () => {
    // info answers ok even after shutdown: only the calls tell the two wirings apart (ADR 0006).
    const shutdown = spyOn(Driver.prototype, "shutdown");
    const releaseOwner = spyOn(Driver.prototype, "releaseOwner");
    try {
      expect(() => shim.emit("onResourceStop", "some-consumer")).not.toThrow();
      expect(shutdown).not.toHaveBeenCalled();
      expect(releaseOwner).toHaveBeenCalledTimes(1);
      expect(releaseOwner).toHaveBeenCalledWith("some-consumer");
      const envelope = callExport("info") as { ok: true; value: Record<string, unknown> };
      expect(envelope.ok).toBe(true);
    } finally {
      shutdown.mockRestore();
      releaseOwner.mockRestore();
    }
  });
});
