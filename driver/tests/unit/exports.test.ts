// driver/tests/unit/exports.test.ts

import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { loadDriverConfig } from "../../src/config/load";
import { registerExports } from "../../src/exports";
import { type FiveMShim, installFiveMShim } from "../support/fivem-shim";

let shim: FiveMShim;

beforeEach(() => {
  shim = installFiveMShim();
});

afterEach(() => {
  shim.uninstall();
});

function registerWith(connectionString: string): Map<string, (...args: unknown[]) => unknown> {
  const registered = new Map<string, (...args: unknown[]) => unknown>();
  const config = loadDriverConfig((name) => (name === "orvex_connection_string" ? connectionString : ""));
  registerExports((name, handler) => registered.set(name, handler), config);
  return registered;
}

describe("info", () => {
  test("reports the dialect chosen by the connection string scheme", () => {
    const info = registerWith("postgres://app:pw@localhost/game").get("info")?.();
    expect(info).toMatchObject({ ok: true, value: { dialect: "postgres", ready: false, tls: null } });
  });

  test("reports the mysql dialect for mariadb://", () => {
    const info = registerWith("mariadb://root@localhost/es").get("info")?.();
    expect(info).toMatchObject({ ok: true, value: { dialect: "mysql" } });
  });

  test("reports no dialect when the configuration is invalid, and never the password", () => {
    const info = registerWith("redis://root:S3ntinel-Pa55@localhost/es").get("info")?.();
    expect(info).toMatchObject({ ok: true, value: { dialect: null } });
    expect(JSON.stringify(info)).not.toContain("S3ntinel-Pa55");
  });
});

describe("ping", () => {
  // TODO(J4): ADR 0004 asks for CONFIG_MISSING on every call. Once ping reaches the pool it
  // must go through requireConfig, and the J0 checklist expectation changes with it.
  test("answers without a configuration until the pool exists (J4)", () => {
    expect(registerWith("").get("ping")?.()).toEqual({ ok: true, value: { latencyMs: 0 } });
  });
});
