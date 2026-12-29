// driver/tests/unit/driver.test.ts
// Driver behind the exports, with an in-memory connector: validation, timings, batch,
// configuration failures, info/stats and the synchronous shutdown.

import { afterEach, describe, expect, test } from "bun:test";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import type { Logger } from "../../src/fivem/log";
import { DriverError } from "../../src/protocol/envelope";
import {
  type FakeDriverConnector,
  fakeDriverConnector,
  OK_RESULT,
  silentLogger,
  sleep,
} from "../support/fake-pool-connection";

const URL = "mysql://app:S3ntinel-Pa55@127.0.0.1:3306/game";

let driver: Driver | undefined;

afterEach(() => {
  driver?.shutdown();
  driver = undefined;
});

function config(url = URL, convars: Record<string, string> = {}) {
  const values: Record<string, string> = { orvex_connection_string: url, orvex_boot_wait_ms: "0", ...convars };
  return loadDriverConfig((name) => values[name] ?? "");
}

function makeDriver(connector: FakeDriverConnector, logger: Logger = silentLogger, url = URL) {
  driver = new Driver(config(url), { connector: connector.open, logger });
  driver.start();
  return driver;
}

async function failureOf(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    return error as DriverError;
  }
  throw new Error("expected a failure");
}

describe("Driver.query", () => {
  test("binds the params read against n and adds durationMs and waitMs", async () => {
    const connector = fakeDriverConnector();
    let seen: readonly unknown[] = [];
    connector.handler = (_sql, params) => {
      seen = params;
      return { ...OK_RESULT, rows: [{ id: 1 }] };
    };
    const result = await makeDriver(connector).query("res", "SELECT ? , ?", { 1: "a" }, 2, undefined);
    expect(seen).toEqual(["a", null]);
    expect(result.rows).toEqual([{ id: 1 }]);
    expect(result.durationMs).toBeGreaterThanOrEqual(0);
    expect(result.waitMs).toBeGreaterThanOrEqual(0);
  });

  test("a statement that leaves a transaction open fails: its writes are rolled back with the connection", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    connector.handler = () => {
      const connection = connector.created[0];
      if (connection !== undefined) connection.holdsTransaction = true;
      return OK_RESULT;
    };
    const error = await failureOf(subject.query("res", "CALL opens_a_transaction()", [], 0, undefined));
    expect(error).toMatchObject({ code: "STATEMENT_UNSUPPORTED", message: expect.stringContaining("rolled back") });
    expect(connector.created[0]?.destroyed).toBe(true);
  });

  test("returns the column names on request", async () => {
    const connector = fakeDriverConnector();
    connector.handler = () => ({ ...OK_RESULT, columns: ["id"] });
    const subject = makeDriver(connector);
    expect((await subject.query("res", "SELECT 1", [], 0, { columns: true })).columns).toEqual(["id"]);
  });

  test("invalid params fail before any connection is used", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    await sleep(5);
    const sent = connector.created[0]?.sent.length;
    const error = await failureOf(subject.query("res", "SELECT ?", [{ nested: 1 }], 1, undefined));
    expect(error.code).toBe("PARAMS_INVALID");
    expect(connector.created[0]?.sent.length).toBe(sent);
  });

  test("gives the connection back to the pool after a failure", async () => {
    const connector = fakeDriverConnector();
    connector.handler = () => {
      throw new DriverError("SYNTAX_ERROR", "syntax error", { dbCode: 1064 });
    };
    const subject = makeDriver(connector);
    await failureOf(subject.query("res", "SELEC 1", [], 0, undefined));
    expect(subject.stats().pool).toMatchObject({ busy: 0, idle: 1 });
  });

  test("large results are counted in stats() by resource, and the warning repeats at most once a minute (A-18)", async () => {
    const lines: string[] = [];
    const logger = { warn: (line: string) => lines.push(line), error: () => undefined };
    let now = 0;
    const connector = fakeDriverConnector();
    connector.handler = () => ({ ...OK_RESULT, rows: Array.from({ length: 10_001 }, () => ({})) });
    driver = new Driver(config(URL), { connector: connector.open, logger, now: () => now });
    driver.start();
    const subject = driver;
    for (let i = 0; i < 3; i += 1) await subject.query("big_reader", "SELECT a FROM t", [], 0, undefined);
    now = 61_000;
    await subject.query("big_reader", "SELECT a FROM t", [], 0, undefined);
    await subject.query("other", "SELECT a FROM t", [], 0, undefined);
    const warnings = lines.filter((line) => line.includes("rows"));
    expect(warnings).toHaveLength(3);
    expect(warnings[1]).toContain("big_reader");
    expect(warnings[1]).toContain("2 more");
    expect(subject.stats().counters.largeResults).toBe(5);
    expect(subject.stats().largeResults).toEqual({ big_reader: 4, other: 1 });
  });

  test("warns once per resource above 10 000 rows, naming no SQL", async () => {
    const lines: string[] = [];
    const logger = { warn: (line: string) => lines.push(line), error: () => undefined };
    const connector = fakeDriverConnector();
    connector.handler = () => ({ ...OK_RESULT, rows: Array.from({ length: 10_001 }, () => ({})) });
    const subject = makeDriver(connector, logger);
    await subject.query("big_reader", "SELECT secret_column FROM t", [], 0, undefined);
    await subject.query("big_reader", "SELECT secret_column FROM t", [], 0, undefined);
    const warnings = lines.filter((line) => line.includes("rows"));
    expect(warnings).toHaveLength(1);
    expect(warnings[0]).toContain("big_reader");
    expect(warnings[0]).not.toContain("secret_column");
  });
});

describe("Driver: orvex_large_result_rows", () => {
  function warningsAt(convars: Record<string, string>, rows: number) {
    const lines: string[] = [];
    const logger = { warn: (line: string) => lines.push(line), error: () => undefined };
    const connector = fakeDriverConnector();
    connector.handler = () => ({ ...OK_RESULT, rows: Array.from({ length: rows }, () => ({})) });
    driver = new Driver(config(URL, convars), { connector: connector.open, logger });
    driver.start();
    return { subject: driver, lines };
  }

  test("a lower threshold warns before the maxRows limit, naming the resource and no SQL", async () => {
    const { subject, lines } = warningsAt({ orvex_large_result_rows: "1000" }, 1001);
    await subject.query("big_reader", "SELECT secret_column FROM t", [], 0, undefined);
    const warnings = lines.filter((line) => line.includes("rows"));
    expect(warnings).toHaveLength(1);
    expect(warnings[0]).toContain("big_reader");
    expect(warnings[0]).toContain("1001 rows");
    expect(warnings[0]).toContain("orvex_large_result_rows");
    expect(warnings[0]).not.toContain("secret_column");
    expect(subject.stats().largeResults).toEqual({ big_reader: 1 });
  });

  test("a result at the threshold is not large", async () => {
    const { subject, lines } = warningsAt({ orvex_large_result_rows: "1000" }, 1000);
    await subject.query("res", "SELECT a FROM t", [], 0, undefined);
    expect(lines.filter((line) => line.includes("rows"))).toEqual([]);
    expect(subject.stats().counters.largeResults).toBe(0);
  });

  test("0 turns the warning and the count off", async () => {
    const { subject, lines } = warningsAt({ orvex_large_result_rows: "0" }, 10_001);
    await subject.query("res", "SELECT a FROM t", [], 0, undefined);
    expect(lines.filter((line) => line.includes("rows"))).toEqual([]);
    expect(subject.stats().largeResults).toEqual({});
  });
});

describe("Driver: shared session safety", () => {
  test("transaction control through query is refused before any connection is used", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    await sleep(5);
    const error = await failureOf(subject.query("res", "START TRANSACTION", [], 0, undefined));
    expect(error.code).toBe("STATEMENT_UNSUPPORTED");
    expect(connector.created[0]?.sent ?? []).toEqual([]);
  });

  test("a statement that changes the session drops its connection after use", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    await subject.query("res", "SET @counter = 1", [], 0, undefined);
    expect(connector.created[0]?.destroyed).toBe(true);
    await subject.query("res", "SELECT 1", [], 0, undefined);
    expect(connector.created).toHaveLength(2);
    expect(connector.created[1]?.destroyed).toBe(false);
  });

  test("a batch with a session statement drops its connection too", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    await subject.batch("res", [{ sql: "SELECT GET_LOCK('job', 1)", params: [], n: 0 }], undefined);
    expect(connector.created[0]?.destroyed).toBe(true);
  });
});

describe("Driver.batch", () => {
  test("result limits apply to the batch as a whole", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector, silentLogger, `${URL}?maxRows=500`);
    await subject.batch("res", [{ sql: "SELECT 1", params: [], n: 0 }], undefined);
    const sent = connector.created[0]?.options.at(-2);
    expect(sent?.limits?.maxRows).toBe(500);
  });

  test("warns once per resource when a batch returns more than 10 000 rows in total", async () => {
    const lines: string[] = [];
    const logger = { warn: (line: string) => lines.push(line), error: () => undefined };
    const connector = fakeDriverConnector();
    connector.handler = (sql) =>
      sql.startsWith("SELECT") ? { ...OK_RESULT, rows: Array.from({ length: 6000 }, () => ({})) } : OK_RESULT;
    const subject = makeDriver(connector, logger);
    const read = { sql: "SELECT a FROM t", params: [], n: 0 };
    await subject.batch("bulk_reader", [read, read], undefined);
    expect(lines.filter((line) => line.includes("bulk_reader"))).toHaveLength(1);
  });

  test("runs the queries in one transaction and returns one result each", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    const { results } = await subject.batch(
      "res",
      [
        { sql: "INSERT INTO t VALUES (?)", params: [1], n: 1 },
        { sql: "INSERT INTO t VALUES (?)", params: [2], n: 1 },
      ],
      undefined,
    );
    expect(results).toHaveLength(2);
    expect(connector.created[0]?.sent.slice(-4)).toEqual([
      "START TRANSACTION",
      "INSERT INTO t VALUES (?)",
      "INSERT INTO t VALUES (?)",
      "COMMIT",
    ]);
  });

  test("an empty batch answers without touching the database", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    await sleep(5);
    expect(await subject.batch("res", [], undefined)).toEqual({ results: [] });
    expect(connector.created[0]?.sent ?? []).toEqual([]);
  });
});

describe("Driver: configuration failures", () => {
  test("every database call answers the configuration error (CONFIG_MISSING)", async () => {
    driver = new Driver(config(""), { connector: fakeDriverConnector().open, logger: silentLogger });
    driver.start();
    expect((await failureOf(driver.query("res", "SELECT 1", [], 0, undefined))).code).toBe("CONFIG_MISSING");
    expect((await failureOf(driver.ping())).code).toBe("CONFIG_MISSING");
    expect((await failureOf(driver.batch("res", [], undefined))).code).toBe("CONFIG_MISSING");
  });

  test("a postgres connection string runs its queries on the pool", async () => {
    const connector = fakeDriverConnector();
    connector.handler = () => ({ ...OK_RESULT, rows: [{ v: 1 }] });
    makeDriver(connector, silentLogger, "postgres://app:pw@localhost/game");
    const result = await (driver as Driver).query("res", "SELECT 1", [], 0, undefined);
    expect(result.rows).toEqual([{ v: 1 }]);
    expect(connector.created).toHaveLength(1);
  });
});

describe("Driver: insertIdColumn", () => {
  test("query passes insertIdColumn to the connection", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    await subject.query("res", "INSERT INTO t (a) VALUES (?) RETURNING id", [1], 1, { insertIdColumn: "id" });
    expect(connector.created[0]?.options.at(-1)?.insertIdColumn).toBe("id");
  });

  test("batch passes each query's insertIdColumn to the connection", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    await subject.batch(
      "res",
      [
        { sql: "INSERT INTO t (a) VALUES (?) RETURNING id", params: [1], n: 1, insertIdColumn: "id" },
        { sql: "UPDATE t SET a = 2", params: [], n: 0 },
      ],
      undefined,
    );
    const columns = connector.created[0]?.options.map((options) => options.insertIdColumn ?? null);
    expect(columns).toEqual([null, "id", null, null]);
  });
});

describe("Driver.info, stats, ping", () => {
  test("info reports the server facts once connected, never the host or the password", async () => {
    const subject = makeDriver(fakeDriverConnector());
    expect(subject.info()).toMatchObject({ dialect: "mysql", ready: false });
    await subject.ping();
    const info = subject.info();
    expect(info).toMatchObject({
      dialect: "mysql",
      flavor: "mariadb",
      serverVersion: "11.4.4-MariaDB",
      ready: true,
      tls: false,
    });
    expect(info.limits).toEqual({ acquireTimeoutMs: 10_000, queryTimeoutMs: 60_000, transactionTimeoutMs: 30_000 });
    expect(JSON.stringify(info)).not.toContain("S3ntinel-Pa55");
    expect(JSON.stringify(info)).not.toContain("127.0.0.1");
  });

  test("info names the game the server runs, gta5 unless the deps say otherwise", () => {
    expect(makeDriver(fakeDriverConnector()).info().game).toBe("gta5");
    driver?.shutdown();
    driver = new Driver(config(URL), { connector: fakeDriverConnector().open, logger: silentLogger, game: "rdr3" });
    expect(driver.info().game).toBe("rdr3");
  });

  test("ping measures a COM_PING", async () => {
    const subject = makeDriver(fakeDriverConnector());
    expect((await subject.ping()).latencyMs).toBeGreaterThanOrEqual(0);
  });

  test("stats count queries and errors by code, without SQL or params", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    await subject.query("res_a", "SELECT 'secret-param'", [], 0, undefined);
    connector.handler = () => {
      throw new DriverError("UNIQUE_VIOLATION", "duplicate", { dbCode: 1062 });
    };
    await failureOf(subject.query("res_b", "INSERT x", [], 0, undefined));
    const stats = subject.stats();
    expect(stats.counters).toMatchObject({ queries: 2, failures: 1 });
    expect(stats.errors).toEqual({ UNIQUE_VIOLATION: 1 });
    expect(stats.resources).toEqual({ res_a: 1, res_b: 1 });
    expect(stats.sessions).toEqual({ open: 0, pinned: 0, waiting: 0, byResource: {} });
    expect(JSON.stringify(stats)).not.toContain("secret-param");
  });

  test("stats time the calls that reach the database", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    await subject.query("res", "SELECT 1", [], 0, undefined);
    await subject.query("res", "SELECT 2", [], 0, undefined);
    await subject.ping();
    const { latency } = subject.stats();
    expect(latency.queries.count).toBe(2);
    expect(latency.queries.totalMs).toBeGreaterThanOrEqual(latency.queries.maxMs);
    expect(latency.queries.maxMs).toBeGreaterThanOrEqual(0);
    expect(latency.pings.count).toBe(1);
    expect(latency.batches.count).toBe(0);
    expect(latency.sessions.count).toBe(0);
  });

  test("stats report the prepared statement cache on MySQL, nothing on PostgreSQL", () => {
    expect(makeDriver(fakeDriverConnector()).stats().statements).toEqual({ hits: 0, misses: 0 });
    driver?.shutdown();
    const pg = makeDriver(fakeDriverConnector(), silentLogger, "postgres://app:S3ntinel-Pa55@127.0.0.1:5432/game");
    expect(pg.stats().statements).toBeNull();
  });
});

describe("Driver.shutdown", () => {
  test("is synchronous and closes the pool: later calls get POOL_CLOSED", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    await subject.ping();
    subject.shutdown();
    expect(connector.created[0]?.destroyed).toBe(true);
    expect((await failureOf(subject.query("res", "SELECT 1", [], 0, undefined))).code).toBe("POOL_CLOSED");
    expect(subject.info().ready).toBe(false);
  });
});

describe("Driver.queryLog (Studio)", () => {
  const LIFETIME_MS = 60_000;

  test("records nothing until the orvexorm resource starts it", async () => {
    const subject = makeDriver(fakeDriverConnector());
    await subject.query("res", "SELECT 1", [], 0, undefined);
    expect(subject.queryLog("orvexorm", "read", undefined)).toEqual({ active: false, capacity: 500, entries: [] });
  });

  test("once started, keeps each statement with its resource, rows and duration, never a param", async () => {
    const connector = fakeDriverConnector();
    connector.handler = (sql) =>
      sql.startsWith("SELECT") ? { ...OK_RESULT, rows: [{ id: 1 }, { id: 2 }] } : { ...OK_RESULT, affectedRows: 1 };
    const subject = makeDriver(connector);
    subject.queryLog("orvexorm", "start", LIFETIME_MS);
    await subject.query("es_extended", "SELECT id FROM users WHERE name = ?", ["S3cret-Param"], 1, undefined);
    await subject.query("qbx_core", "UPDATE players SET money = ? WHERE id = ?", [5, 1], 2, undefined);
    const log = subject.queryLog("orvexorm", "read", undefined);
    expect(log.active).toBe(true);
    expect(log.entries).toMatchObject([
      { resource: "qbx_core", sql: "UPDATE players SET money = ? WHERE id = ?", rows: 0, affectedRows: 1, error: null },
      { resource: "es_extended", sql: "SELECT id FROM users WHERE name = ?", rows: 2, error: null },
    ]);
    expect(log.entries[0]?.durationMs).toBeGreaterThanOrEqual(0);
    expect(JSON.stringify(log)).not.toContain("S3cret-Param");
  });

  test("keeps a failed statement with its stable code, never the server message", async () => {
    const connector = fakeDriverConnector();
    connector.handler = () => {
      throw new DriverError("UNIQUE_VIOLATION", "duplicate", { dbMessage: "Duplicate entry 'S3cret' for key" });
    };
    const subject = makeDriver(connector);
    subject.queryLog("orvexorm", "start", LIFETIME_MS);
    await failureOf(subject.query("res", "INSERT INTO t VALUES (?)", ["S3cret"], 1, undefined));
    const log = subject.queryLog("orvexorm", "read", undefined);
    expect(log.entries).toMatchObject([{ resource: "res", rows: null, error: "UNIQUE_VIOLATION" }]);
    expect(JSON.stringify(log)).not.toContain("S3cret");
  });

  test("a batch adds one entry per query", async () => {
    const subject = makeDriver(fakeDriverConnector());
    subject.queryLog("orvexorm", "start", LIFETIME_MS);
    await subject.batch(
      "res",
      [
        { sql: "INSERT INTO a VALUES (?)", params: [1], n: 1 },
        { sql: "INSERT INTO b VALUES (?)", params: [2], n: 1 },
      ],
      undefined,
    );
    const { entries } = subject.queryLog("orvexorm", "read", undefined);
    expect(entries.map((entry) => entry.sql)).toEqual(["INSERT INTO b VALUES (?)", "INSERT INTO a VALUES (?)"]);
  });

  test("a batch counts its pool wait on its first entry, like a query does", async () => {
    const connector = fakeDriverConnector();
    connector.handler = async (sql) => {
      if (sql === "SELECT SLEEP(1)") await sleep(80);
      return OK_RESULT;
    };
    const subject = makeDriver(connector, silentLogger, `${URL}?poolSize=1`);
    subject.queryLog("orvexorm", "start", LIFETIME_MS);
    const holder = subject.query("res", "SELECT SLEEP(1)", [], 0, undefined);
    await sleep(5);
    const { results } = await subject.batch(
      "res",
      [
        { sql: "INSERT INTO a VALUES (?)", params: [1], n: 1 },
        { sql: "INSERT INTO b VALUES (?)", params: [2], n: 1 },
      ],
      undefined,
    );
    await holder;
    const [first, second] = results;
    expect(first?.waitMs).toBeGreaterThan(40);
    const { entries } = subject.queryLog("orvexorm", "read", undefined);
    const logged = (sql: string) => entries.find((entry) => entry.sql === sql)?.durationMs;
    expect(logged("INSERT INTO a VALUES (?)")).toBeCloseTo((first?.durationMs ?? 0) + (first?.waitMs ?? 0), 0);
    expect(logged("INSERT INTO b VALUES (?)")).toBeCloseTo(second?.durationMs ?? 0, 0);
  });

  test("a failed batch adds its failing query with the error code", async () => {
    const connector = fakeDriverConnector();
    connector.handler = (sql) => {
      if (sql.startsWith("INSERT INTO b")) throw new DriverError("NOT_NULL_VIOLATION", "null");
      return OK_RESULT;
    };
    const subject = makeDriver(connector);
    subject.queryLog("orvexorm", "start", LIFETIME_MS);
    await failureOf(
      subject.batch(
        "res",
        [
          { sql: "INSERT INTO a VALUES (?)", params: [1], n: 1 },
          { sql: "INSERT INTO b VALUES (?)", params: [2], n: 1 },
        ],
        undefined,
      ),
    );
    const { entries } = subject.queryLog("orvexorm", "read", undefined);
    expect(entries).toMatchObject([{ sql: "INSERT INTO b VALUES (?)", error: "NOT_NULL_VIOLATION", rows: null }]);
  });

  test("a batch refused before any query runs adds one line for the batch, not for its first query", async () => {
    const connector = fakeDriverConnector();
    const subject = makeDriver(connector);
    subject.queryLog("orvexorm", "start", LIFETIME_MS);
    const failure = await failureOf(
      subject.batch(
        "res",
        [
          { sql: "INSERT INTO a VALUES (?)", params: [1], n: 1 },
          { sql: "INSERT INTO b VALUES (?)", params: [2], n: 1 },
        ],
        { bogus: true },
      ),
    );
    expect(failure.code).toBe("PARAMS_INVALID");
    const { entries } = subject.queryLog("orvexorm", "read", undefined);
    expect(entries).toMatchObject([
      { resource: "res", sql: "batch of 2 statements", error: "PARAMS_INVALID", rows: null },
    ]);
    expect(JSON.stringify(entries)).not.toContain("INSERT INTO a");
  });

  test("a batch query refused by validation is logged with its own SQL, like a query is", async () => {
    const subject = makeDriver(fakeDriverConnector());
    subject.queryLog("orvexorm", "start", LIFETIME_MS);
    await failureOf(
      subject.batch(
        "res",
        [
          { sql: "INSERT INTO a VALUES (?)", params: [1], n: 1 },
          { sql: "LOCK TABLES a WRITE", params: [], n: 0 },
        ],
        undefined,
      ),
    );
    const { entries } = subject.queryLog("orvexorm", "read", undefined);
    expect(entries).toMatchObject([{ sql: "LOCK TABLES a WRITE", error: "STATEMENT_UNSUPPORTED" }]);
  });

  test("a configuration error is logged for a batch as for a query", async () => {
    driver = new Driver(config(""), { connector: fakeDriverConnector().open, logger: silentLogger });
    driver.queryLog("orvexorm", "start", LIFETIME_MS);
    await failureOf(driver.query("res", "SELECT 1", [], 0, undefined));
    await failureOf(driver.batch("res", [{ sql: "SELECT 2", params: [], n: 0 }], undefined));
    const { entries } = driver.queryLog("orvexorm", "read", undefined);
    expect(entries).toMatchObject([
      { sql: "batch of 1 statement", error: "CONFIG_MISSING" },
      { sql: "SELECT 1", error: "CONFIG_MISSING" },
    ]);
  });

  test("a statement of an interactive transaction is kept with its resource and rows", async () => {
    const connector = fakeDriverConnector();
    connector.handler = (sql) => (sql.startsWith("SELECT") ? { ...OK_RESULT, rows: [{ id: 1 }] } : OK_RESULT);
    const subject = makeDriver(connector);
    subject.queryLog("orvexorm", "start", LIFETIME_MS);
    const { sessionId } = await subject.begin("shop", undefined);
    await subject.sessionQuery("shop", sessionId, "SELECT id FROM items WHERE owner = ?", ["S3cret"], 1, undefined);
    await subject.commit("shop", sessionId);
    const { entries } = subject.queryLog("orvexorm", "read", undefined);
    expect(entries).toMatchObject([
      { resource: "shop", sql: "SELECT id FROM items WHERE owner = ?", rows: 1, error: null },
    ]);
    expect(JSON.stringify(entries)).not.toContain("S3cret");
  });

  test("a log that expires while a call runs neither throws nor records it", async () => {
    let clock = 0;
    const connector = fakeDriverConnector();
    connector.handler = (sql) => {
      if (sql.startsWith("INSERT")) throw new DriverError("UNIQUE_VIOLATION", "duplicate");
      clock += 2 * LIFETIME_MS;
      return OK_RESULT;
    };
    driver = new Driver(config(), { connector: connector.open, logger: silentLogger, now: () => clock });
    driver.start();
    driver.queryLog("orvexorm", "start", LIFETIME_MS);
    expect((await driver.query("res", "SELECT 1", [], 0, undefined)).rows).toEqual([]);
    expect(driver.queryLog("orvexorm", "read", undefined)).toEqual({ active: false, capacity: 500, entries: [] });
    driver.queryLog("orvexorm", "start", LIFETIME_MS);
    connector.handler = (sql) => {
      clock += 2 * LIFETIME_MS;
      throw new DriverError("UNIQUE_VIOLATION", sql);
    };
    expect((await failureOf(driver.query("res", "INSERT INTO t VALUES (1)", [], 0, undefined))).code).toBe(
      "UNIQUE_VIOLATION",
    );
    expect(driver.queryLog("orvexorm", "read", undefined).entries).toEqual([]);
  });

  test("stop forgets everything and records nothing more", async () => {
    const subject = makeDriver(fakeDriverConnector());
    subject.queryLog("orvexorm", "start", LIFETIME_MS);
    await subject.query("res", "SELECT 1", [], 0, undefined);
    expect(subject.queryLog("orvexorm", "stop", undefined)).toEqual({ active: false, capacity: 500, entries: [] });
    await subject.query("res", "SELECT 2", [], 0, undefined);
    expect(subject.queryLog("orvexorm", "read", undefined).entries).toEqual([]);
  });

  test("only the resource that runs the driver may start, stop or read it", async () => {
    const subject = makeDriver(fakeDriverConnector());
    for (const command of ["start", "stop", "read"]) {
      expect(() => subject.queryLog("rogue", command, LIFETIME_MS)).toThrow(
        expect.objectContaining({ code: "PERMISSION_DENIED" }),
      );
    }
    expect(subject.queryLog("orvexorm", "read", undefined).active).toBe(false);
  });

  test("an unknown command is PARAMS_INVALID", () => {
    const subject = makeDriver(fakeDriverConnector());
    expect(() => subject.queryLog("orvexorm", "drop", undefined)).toThrow(
      expect.objectContaining({ code: "PARAMS_INVALID" }),
    );
  });

  test("answers without a valid configuration: the Studio can still open", () => {
    driver = new Driver(config(""), { connector: fakeDriverConnector().open, logger: silentLogger });
    expect(driver.queryLog("orvexorm", "start", LIFETIME_MS).active).toBe(true);
  });
});
