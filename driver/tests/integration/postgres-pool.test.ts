// driver/tests/integration/postgres-pool.test.ts
// J5 through the driver, as the exports call it, on PostgreSQL 14 and 17: postgres://
// queries and batches on the pool (insertIdColumn, atomic batch with error.index, timeout
// with cancellation), info and stats, shutdown, local in clear text and remote over TLS.

import { afterAll, afterEach, beforeAll, describe, expect, setDefaultTimeout, test } from "bun:test";
import pg from "pg";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import type { DriverError } from "../../src/protocol/envelope";
import { silentLogger } from "../support/fake-pool-connection";
import { TEST_TIMEOUT_MS, waitUntil } from "../support/wait";
import { assertPgServersUp, PG_DATABASE, PG_SERVERS, pgLocalUrl, pgRemoteUrl, SCRAM } from "./pg-servers";
import { CA, DOCKER_DIR } from "./servers";

// Polling file: the deadline of waitUntil must end before the test does (support/wait.ts).
setDefaultTimeout(TEST_TIMEOUT_MS);

beforeAll(assertPgServersUp);

const drivers: Driver[] = [];

afterEach(() => {
  for (const driver of drivers.splice(0)) driver.shutdown();
});

function startDriver(url: string, convars: Record<string, string> = {}): Driver {
  const values: Record<string, string> = { orvex_connection_string: url, ...convars };
  const driver = new Driver(
    loadDriverConfig((name) => values[name] ?? ""),
    { logger: silentLogger, resourceDir: DOCKER_DIR },
  );
  driver.start();
  drivers.push(driver);
  return driver;
}

async function failure(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    return error as DriverError;
  }
  throw new Error("expected a failure");
}

describe.each(PG_SERVERS)("$service", (server) => {
  let oracle: pg.Client;

  beforeAll(async () => {
    oracle = new pg.Client({
      host: "127.0.0.1",
      port: server.localPort,
      user: SCRAM.user,
      password: SCRAM.password,
      database: PG_DATABASE,
    });
    await oracle.connect();
    await oracle.query("DROP TABLE IF EXISTS pool_pg");
    await oracle.query("CREATE TABLE pool_pg (id serial PRIMARY KEY, name text UNIQUE, n int NOT NULL DEFAULT 0)");
  });

  afterAll(async () => {
    await oracle?.query("DROP TABLE IF EXISTS pool_pg");
    await oracle?.end();
  });

  test("query: rows, insertIdColumn through RETURNING, info reports postgres", async () => {
    const driver = startDriver(pgLocalUrl(server));
    const inserted = await driver.query("res", "INSERT INTO pool_pg (name) VALUES (?) RETURNING id", ["alpha"], 1, {
      insertIdColumn: "id",
    });
    expect(inserted.affectedRows).toBe(1);
    expect(typeof inserted.insertId).toBe("number");
    expect(inserted.changedRows).toBeNull();
    const read = await driver.query(
      "res",
      "SELECT name FROM pool_pg WHERE id = ?",
      { 1: inserted.insertId },
      1,
      undefined,
    );
    expect(read.rows).toEqual([{ name: "alpha" }]);
    expect(driver.info()).toMatchObject({ dialect: "postgres", flavor: "postgres", ready: true, tls: false });
    expect(driver.info().serverVersion?.startsWith(`${server.major}.`)).toBe(true);
  });

  test("batch: atomic, insertIdColumn per query, error.index on failure and nothing written", async () => {
    const driver = startDriver(pgLocalUrl(server));
    const { results } = await driver.batch(
      "res",
      [
        { sql: "INSERT INTO pool_pg (name) VALUES (?) RETURNING id", params: ["b1"], n: 1, insertIdColumn: "id" },
        { sql: "UPDATE pool_pg SET n = n + 1 WHERE name = ?", params: ["b1"], n: 1 },
      ],
      undefined,
    );
    expect(typeof results[0]?.insertId).toBe("number");
    expect(results[1]?.affectedRows).toBe(1);

    const error = await failure(
      driver.batch(
        "res",
        [
          { sql: "INSERT INTO pool_pg (name) VALUES (?)", params: ["b2"], n: 1 },
          { sql: "UPDATE pool_pg SET n = 5 WHERE name = ?", params: ["b2"], n: 1 },
          { sql: "INSERT INTO pool_pg (name) VALUES (?)", params: ["b1"], n: 1 },
        ],
        undefined,
      ),
    );
    expect(error).toMatchObject({ code: "UNIQUE_VIOLATION", details: { index: 3 } });
    const { rows } = await oracle.query("SELECT count(*)::int AS n FROM pool_pg WHERE name = 'b2'");
    expect(rows).toEqual([{ n: 0 }]);
    expect(driver.stats().pool).toMatchObject({ busy: 0 });
  });

  test("batch: a DDL that fails rolls everything back (no implicit commit on PostgreSQL)", async () => {
    const driver = startDriver(pgLocalUrl(server));
    const error = await failure(
      driver.batch(
        "res",
        [
          { sql: "INSERT INTO pool_pg (name) VALUES (?)", params: ["ddl1"], n: 1 },
          { sql: "CREATE TABLE pool_pg (id int)", params: [], n: 0 },
        ],
        undefined,
      ),
    );
    expect(error).toMatchObject({ code: "DUPLICATE_OBJECT", details: { index: 2 } });
    const { rows } = await oracle.query("SELECT count(*)::int AS n FROM pool_pg WHERE name = 'ddl1'");
    expect(rows).toEqual([{ n: 0 }]);
    expect(driver.stats().pool).toMatchObject({ busy: 0 });
  });

  test("transaction control on the pool is refused; the connection after a SET is dropped", async () => {
    const driver = startDriver(pgLocalUrl(server));
    expect((await failure(driver.query("res", "BEGIN", [], 0, undefined))).code).toBe("STATEMENT_UNSUPPORTED");
    expect((await failure(driver.query("res", "END", [], 0, undefined))).code).toBe("STATEMENT_UNSUPPORTED");
    await driver.query("res", "SET search_path TO pg_catalog", [], 0, undefined);
    const { rows } = await driver.query("res", "SELECT current_setting('search_path') AS v", [], 0, undefined);
    expect(rows[0]?.v).not.toBe("pg_catalog");
  });

  test("timeout: QUERY_TIMEOUT, the query canceled, the pool back at rest", async () => {
    const driver = startDriver(pgLocalUrl(server));
    const error = await failure(driver.query("res", "SELECT pg_sleep(5)", [], 0, { timeoutMs: 300 }));
    expect(error.code).toBe("QUERY_TIMEOUT");
    await waitUntil(() => (driver.stats().pool?.busy ?? 1) === 0);
    expect(driver.stats().pool).toMatchObject({ busy: 0, idle: 1 });
    expect((await driver.query("res", "SELECT 1 AS v", [], 0, undefined)).rows).toEqual([{ v: 1 }]);
  });

  test("remote over TLS: ping and query", async () => {
    const driver = startDriver(pgRemoteUrl(server, SCRAM, CA));
    expect((await driver.ping()).latencyMs).toBeGreaterThanOrEqual(0);
    expect(driver.info().tls).toBe(true);
    expect((await driver.query("res", "SELECT ?::int + 1 AS v", [1], 1, undefined)).rows).toEqual([{ v: 2 }]);
  });

  test("a wrong password: AUTH_FAILED, without retry loop", async () => {
    const driver = startDriver(pgLocalUrl(server, { ...SCRAM, password: "nope" }), { orvex_boot_wait_ms: "0" });
    expect((await failure(driver.query("res", "SELECT 1", [], 0, undefined))).code).toBe("AUTH_FAILED");
    expect(driver.stats().pool?.breaker).toBe("open");
  });

  test("shutdown closes every connection of the pool on the server", async () => {
    const driver = startDriver(pgLocalUrl(server));
    await Promise.all([1, 2, 3].map(() => driver.query("res", "SELECT pg_sleep(0.05)", [], 0, undefined)));
    driver.shutdown();
    const count = async () => {
      const { rows } = await oracle.query(
        "SELECT count(*)::int AS n FROM pg_stat_activity WHERE application_name = 'orvexorm' AND usename = $1",
        [SCRAM.user],
      );
      return Number(rows[0]?.n);
    };
    await waitUntil(async () => (await count()) === 0);
    expect(await count()).toBe(0);
  });
});
