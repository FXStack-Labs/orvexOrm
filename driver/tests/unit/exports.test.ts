// driver/tests/unit/exports.test.ts

import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import { EXPORT_NAMES, registerExports } from "../../src/exports";
import { DriverError } from "../../src/protocol/envelope";
import { fakeDriverConnector, OK_RESULT, silentLogger } from "../support/fake-pool-connection";
import { type FiveMShim, installFiveMShim } from "../support/fivem-shim";

let shim: FiveMShim;
let driver: Driver | undefined;

beforeEach(() => {
  shim = installFiveMShim();
});

afterEach(() => {
  driver?.shutdown();
  driver = undefined;
  shim.uninstall();
});

type Exported = (...args: unknown[]) => unknown;

function registerWith(connectionString: string, connector = fakeDriverConnector()): Map<string, Exported> {
  const registered = new Map<string, Exported>();
  const config = loadDriverConfig((name) => {
    if (name === "orvex_connection_string") return connectionString;
    return name === "orvex_boot_wait_ms" ? "0" : "";
  });
  driver = new Driver(config, { connector: connector.open, logger: silentLogger });
  driver.start();
  registerExports((name, handler) => registered.set(name, handler), driver);
  return registered;
}

describe("registration", () => {
  test("registers the query, batch, session, info, stats and ping exports", () => {
    expect([...registerWith("mysql://root@localhost/es").keys()]).toEqual([...EXPORT_NAMES]);
  });
});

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

describe("query", () => {
  test("resolves to a success envelope with the result and its timings", async () => {
    const connector = fakeDriverConnector();
    connector.handler = () => ({ ...OK_RESULT, rows: [{ id: 7 }] });
    const envelope = await registerWith("mysql://root@localhost/es", connector).get("query")?.("SELECT ?", [7], 1);
    expect(envelope).toMatchObject({ ok: true, value: { rows: [{ id: 7 }], affectedRows: 0, insertId: null } });
  });

  test("an invalid call resolves to a PARAMS_INVALID envelope, never a rejection", async () => {
    const envelope = await registerWith("mysql://root@localhost/es").get("query")?.("SELECT ?", [{}], 1);
    expect(envelope).toMatchObject({ ok: false, error: { code: "PARAMS_INVALID", index: 1 } });
  });

  test("hands its options to the connection", async () => {
    const connector = fakeDriverConnector();
    const options = { columns: true, insertIdColumn: "id", timeoutMs: 1000 };
    const envelope = await registerWith("mysql://root@localhost/es", connector).get("query")?.(
      "SELECT ?",
      [7],
      1,
      options,
    );
    expect(envelope).toMatchObject({ ok: true });
    expect(connector.created[0]?.options[0]).toMatchObject(options);
  });

  test("records the calling resource, read synchronously at entry", async () => {
    const exported = registerWith("mysql://root@localhost/es");
    shim.setInvokingResource("es_extended");
    const pending = exported.get("query")?.("SELECT 1", [], 0);
    shim.setInvokingResource("someone_else");
    await pending;
    expect(driver?.stats().resources).toEqual({ es_extended: 1 });
  });
});

describe("batch", () => {
  test("a failing query gives its index in the error envelope", async () => {
    const connector = fakeDriverConnector();
    connector.handler = (sql) => {
      if (sql === "INSERT bad") throw new DriverError("SYNTAX_ERROR", "x");
      return OK_RESULT;
    };
    const envelope = await registerWith("mysql://root@localhost/es", connector).get("batch")?.([
      { sql: "INSERT a", n: 0 },
      { sql: "INSERT b", n: 0 },
      { sql: "INSERT bad", n: 0 },
    ]);
    expect(envelope).toMatchObject({ ok: false, error: { code: "SYNTAX_ERROR", index: 3 } });
  });

  test("hands its options to the connection (timeoutMs below the 60 s default)", async () => {
    const connector = fakeDriverConnector();
    const envelope = await registerWith("mysql://root@localhost/es", connector).get("batch")?.(
      [{ sql: "INSERT a", n: 0 }],
      { timeoutMs: 1000 },
    );
    expect(envelope).toMatchObject({ ok: true });
    const connection = connector.created[0];
    expect(connection?.sent).toEqual(["START TRANSACTION", "INSERT a", "COMMIT"]);
    expect(connection?.options[0]?.timeoutMs).toBe(1000);
    expect(connection?.options[1]?.timeoutMs).toBeLessThanOrEqual(1000);
  });
});

describe("sessionQuery", () => {
  test("hands its options to the connection", async () => {
    const connector = fakeDriverConnector();
    const exported = registerWith("mysql://root@localhost/es", connector);
    const begun = (await exported.get("begin")?.()) as { value: { sessionId: string } };
    const options = { columns: true, insertIdColumn: "id", timeoutMs: 1000 };
    const envelope = await exported.get("sessionQuery")?.(begun.value.sessionId, "SELECT ?", [7], 1, options);
    expect(envelope).toMatchObject({ ok: true });
    const connection = connector.created[0];
    expect(connection?.sent).toEqual(["START TRANSACTION", "SELECT ?"]);
    expect(connection?.options[1]).toMatchObject(options);
  });
});

describe("randomBytes", () => {
  test("returns secure random hex of the requested byte length", () => {
    const envelope = registerWith("mysql://root@localhost/es").get("randomBytes")?.(16);
    expect(envelope).toMatchObject({ ok: true });
    expect((envelope as { value: string }).value).toMatch(/^[0-9a-f]{32}$/);
  });

  test("rejects an invalid count with an error envelope, never a rejection", () => {
    expect(registerWith("mysql://root@localhost/es").get("randomBytes")?.(0)).toMatchObject({ ok: false });
  });

  test("a count out of [1, 4096] is PARAMS_INVALID (bad input, not a driver bug), naming no value", () => {
    const exported = registerWith("mysql://root@localhost/es");
    for (const count of [0, 4097, 123457]) {
      expect(exported.get("randomBytes")?.(count)).toMatchObject({ ok: false, error: { code: "PARAMS_INVALID" } });
    }
    const envelope = exported.get("randomBytes")?.(123457) as { error: { message: string } };
    expect(envelope.error.message).not.toContain("123457");
  });
});

describe("ping and stats", () => {
  test("ping reaches the pool: CONFIG_MISSING without a connection string (ADR 0004)", async () => {
    expect(await registerWith("").get("ping")?.()).toMatchObject({ ok: false, error: { code: "CONFIG_MISSING" } });
  });

  test("ping answers a latency once connected", async () => {
    expect(await registerWith("mysql://root@localhost/es").get("ping")?.()).toMatchObject({
      ok: true,
      value: { latencyMs: expect.any(Number) },
    });
  });

  test("stats answers synchronously", () => {
    expect(registerWith("mysql://root@localhost/es").get("stats")?.()).toMatchObject({
      ok: true,
      value: { counters: { queries: 0 } },
    });
  });
});

describe("queryLog", () => {
  test("answers the orvexorm resource, which serves the Studio", () => {
    const registered = registerWith("mysql://root@localhost/es");
    shim.setInvokingResource("orvexorm");
    expect(registered.get("queryLog")?.("start", 60_000)).toMatchObject({
      ok: true,
      value: { active: true, capacity: 500, entries: [] },
    });
  });

  test("refuses any other resource with PERMISSION_DENIED", () => {
    const registered = registerWith("mysql://root@localhost/es");
    shim.setInvokingResource("rogue");
    expect(registered.get("queryLog")?.("read")).toMatchObject({ ok: false, error: { code: "PERMISSION_DENIED" } });
  });
});
