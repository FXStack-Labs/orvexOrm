// driver/tests/integration/sessions.test.ts
// J10 against real servers (MySQL 8.0 / 8.4, MariaDB 10.4 / 11.4, PostgreSQL 14 / 17):
// interactive sessions through the Driver, as the exports call them. An oracle connection
// (mysql2 / pg) checks what other clients see: commits, rollbacks, row locks.

import { afterAll, afterEach, beforeAll, describe, expect, test } from "bun:test";
import mysql from "mysql2/promise";
import pg from "pg";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import type { DriverError } from "../../src/protocol/envelope";
import { silentLogger } from "../support/fake-pool-connection";
import { assertPgServersUp, PG_DATABASE, PG_SERVERS, pgLocalUrl, SCRAM } from "./pg-servers";
import { assertServersUp, DATABASE, DOCKER_DIR, defaultUser, localUrl, TLS_SERVERS } from "./servers";

type Oracle = {
  rows(sql: string, params?: unknown[]): Promise<Array<Record<string, unknown>>>;
  close(): Promise<void>;
};

type Family = {
  readonly name: string;
  readonly url: string;
  readonly sleep: (seconds: number) => string;
  readonly oracle: () => Promise<Oracle>;
};

const TABLE = "session_it";

function mysqlFamily(server: (typeof TLS_SERVERS)[number]): Family {
  const who = defaultUser(server);
  return {
    name: server.service,
    url: localUrl(server, who),
    sleep: (seconds) => `SELECT SLEEP(${seconds})`,
    oracle: async () => {
      const connection = await mysql.createConnection({
        host: "127.0.0.1",
        port: server.localPort,
        user: who.user,
        password: who.password,
        database: DATABASE,
      });
      return {
        rows: async (sql, params = []) => (await connection.query(sql, params))[0] as Array<Record<string, unknown>>,
        close: () => connection.end(),
      };
    },
  };
}

function pgFamily(server: (typeof PG_SERVERS)[number]): Family {
  return {
    name: server.service,
    url: pgLocalUrl(server),
    sleep: (seconds) => `SELECT pg_sleep(${seconds})`,
    oracle: async () => {
      const client = new pg.Client({
        host: "127.0.0.1",
        port: server.localPort,
        user: SCRAM.user,
        password: SCRAM.password,
        database: PG_DATABASE,
      });
      await client.connect();
      return {
        rows: async (sql, params = []) => {
          let n = 0;
          return (
            await client.query(
              sql.replace(/\?/g, () => `$${++n}`),
              params,
            )
          ).rows;
        },
        close: () => client.end(),
      };
    },
  };
}

const FAMILIES: Family[] = [...TLS_SERVERS.map(mysqlFamily), ...PG_SERVERS.map(pgFamily)];

beforeAll(async () => {
  await assertServersUp();
  await assertPgServersUp();
});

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

/** True when the oracle can lock the row at once (NOWAIT on every database). */
async function lockable(oracle: Oracle, id: number): Promise<boolean> {
  try {
    await oracle.rows(`SELECT id FROM ${TABLE} WHERE id = ? FOR UPDATE NOWAIT`, [id]);
    return true;
  } catch {
    return false;
  }
}

async function msUntilLockable(oracle: Oracle, id: number, limitMs = 5000): Promise<number> {
  const startedAt = performance.now();
  while (performance.now() - startedAt < limitMs) {
    if (await lockable(oracle, id)) return performance.now() - startedAt;
    await Bun.sleep(20);
  }
  return Number.POSITIVE_INFINITY;
}

describe.each(FAMILIES)("$name", (family) => {
  let oracle: Oracle;

  beforeAll(async () => {
    oracle = await family.oracle();
    await oracle.rows(`DROP TABLE IF EXISTS ${TABLE}`);
    await oracle.rows(`CREATE TABLE ${TABLE} (id INT PRIMARY KEY, balance INT NOT NULL)`);
  });

  afterAll(async () => {
    await oracle?.rows(`DROP TABLE IF EXISTS ${TABLE}`);
    await oracle?.close();
  });

  async function reset(...rows: Array<[number, number]>): Promise<void> {
    await oracle.rows(`DELETE FROM ${TABLE}`);
    for (const [id, balance] of rows) await oracle.rows(`INSERT INTO ${TABLE} VALUES (?, ?)`, [id, balance]);
  }

  async function balance(id: number): Promise<number | null> {
    const rows = await oracle.rows(`SELECT balance FROM ${TABLE} WHERE id = ?`, [id]);
    return rows[0] === undefined ? null : Number(rows[0].balance);
  }

  function idle(driver: Driver): void {
    expect(driver.stats().sessions).toMatchObject({ open: 0, pinned: 0 });
    expect(driver.stats().pool?.busy).toBe(0);
  }

  test("read, decide, write, commit: visible to others only after the commit", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const { sessionId } = await driver.begin("shop", undefined);
    const read = await driver.sessionQuery(
      "shop",
      sessionId,
      `SELECT balance FROM ${TABLE} WHERE id = ? FOR UPDATE`,
      [1],
      1,
      undefined,
    );
    const current = Number(read.rows[0]?.balance);
    expect(current).toBe(100);
    await driver.sessionQuery(
      "shop",
      sessionId,
      `UPDATE ${TABLE} SET balance = ? WHERE id = ?`,
      [current - 30, 1],
      2,
      undefined,
    );
    expect(await balance(1)).toBe(100);
    await driver.commit("shop", sessionId);
    expect(await balance(1)).toBe(70);
    idle(driver);
  });

  test("DDL inside a session: MySQL/MariaDB report COMMIT_UNKNOWN, later writes are refused (S5)", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const { sessionId } = await driver.begin("shop", undefined);
    await driver.sessionQuery("shop", sessionId, `UPDATE ${TABLE} SET balance = 1 WHERE id = ?`, [1], 1, undefined);
    const ddl = `CREATE TABLE IF NOT EXISTS ${TABLE}_ddl (id INT)`;
    if (family.name.startsWith("postgres")) {
      await driver.sessionQuery("shop", sessionId, ddl, [], 0, undefined);
      await driver.rollback("shop", sessionId);
      expect(await balance(1)).toBe(100);
    } else {
      const error = await failure(driver.sessionQuery("shop", sessionId, ddl, [], 0, undefined));
      expect(error.code).toBe("COMMIT_UNKNOWN");
      const next = `UPDATE ${TABLE} SET balance = 2 WHERE id = ?`;
      expect((await failure(driver.sessionQuery("shop", sessionId, next, [1], 1, undefined))).code).toBe("TX_ABORTED");
      await driver.rollback("shop", sessionId);
      expect(await balance(1)).toBe(1);
    }
    await oracle.rows(`DROP TABLE IF EXISTS ${TABLE}_ddl`);
    idle(driver);
  });

  test("rollback writes nothing and is idempotent", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const { sessionId } = await driver.begin("shop", undefined);
    await driver.sessionQuery("shop", sessionId, `UPDATE ${TABLE} SET balance = 0 WHERE id = ?`, [1], 1, undefined);
    expect(await driver.rollback("shop", sessionId)).toEqual({ alreadyClosed: false });
    expect(await driver.rollback("shop", sessionId)).toEqual({ alreadyClosed: true });
    expect(await balance(1)).toBe(100);
    idle(driver);
  });

  test("time limit: the server rolls back, commit is SESSION_EXPIRED, rollback alreadyClosed", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const { sessionId } = await driver.begin("shop", { timeoutMs: 1000 });
    await driver.sessionQuery("shop", sessionId, `UPDATE ${TABLE} SET balance = 1 WHERE id = ?`, [1], 1, undefined);
    expect(await lockable(oracle, 1)).toBe(false);
    await Bun.sleep(1300);
    expect(await lockable(oracle, 1)).toBe(true);
    expect(await balance(1)).toBe(100);
    expect((await failure(driver.commit("shop", sessionId))).code).toBe("SESSION_EXPIRED");
    expect(await driver.rollback("shop", sessionId)).toEqual({ alreadyClosed: true });
    idle(driver);
  });

  test("another resource gets SESSION_FOREIGN; a concurrent call SESSION_BUSY", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const { sessionId } = await driver.begin("shop", undefined);
    expect((await failure(driver.commit("bank", sessionId))).code).toBe("SESSION_FOREIGN");
    const slow = driver.sessionQuery("shop", sessionId, family.sleep(0.5), [], 0, undefined);
    expect((await failure(driver.sessionQuery("shop", sessionId, "SELECT 1", [], 0, undefined))).code).toBe(
      "SESSION_BUSY",
    );
    await slow;
    await driver.commit("shop", sessionId);
    idle(driver);
  });

  test("an error aborts the session the same way on every database (TX_ABORTED)", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const { sessionId } = await driver.begin("shop", undefined);
    await driver.sessionQuery("shop", sessionId, `UPDATE ${TABLE} SET balance = 5 WHERE id = ?`, [1], 1, undefined);
    const duplicate = await failure(
      driver.sessionQuery("shop", sessionId, `INSERT INTO ${TABLE} VALUES (?, ?)`, [1, 1], 2, undefined),
    );
    expect(duplicate.code).toBe("UNIQUE_VIOLATION");
    expect((await failure(driver.sessionQuery("shop", sessionId, "SELECT 1", [], 0, undefined))).code).toBe(
      "TX_ABORTED",
    );
    expect((await failure(driver.commit("shop", sessionId))).code).toBe("TX_ABORTED");
    await driver.rollback("shop", sessionId);
    expect(await balance(1)).toBe(100);
    idle(driver);
  });

  test("a stopped consumer holding a row lock releases it in under 1 s", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const { sessionId } = await driver.begin("shop", undefined);
    await driver.sessionQuery("shop", sessionId, `SELECT id FROM ${TABLE} WHERE id = ? FOR UPDATE`, [1], 1, undefined);
    expect(await lockable(oracle, 1)).toBe(false);
    driver.releaseOwner("shop");
    expect(await msUntilLockable(oracle, 1)).toBeLessThan(1000);
    await Bun.sleep(50);
    idle(driver);
  });

  test("a consumer stopped during a running query: interrupted, lock released quickly", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const { sessionId } = await driver.begin("shop", undefined);
    await driver.sessionQuery("shop", sessionId, `UPDATE ${TABLE} SET balance = 2 WHERE id = ?`, [1], 1, undefined);
    const running = failure(driver.sessionQuery("shop", sessionId, family.sleep(30), [], 0, undefined));
    await Bun.sleep(200);
    driver.releaseOwner("shop");
    expect((await running).code).toBe("SESSION_EXPIRED");
    expect(await msUntilLockable(oracle, 1)).toBeLessThan(1500);
    expect(await balance(1)).toBe(100);
    await Bun.sleep(100);
    idle(driver);
  });

  test("the per-resource quota: POOL_TIMEOUT naming the open sessions", async () => {
    const driver = startDriver(`${family.url}?acquireTimeout=300`);
    const first = await driver.begin("shop", undefined);
    const second = await driver.begin("shop", undefined);
    const error = await failure(driver.begin("shop", undefined));
    expect(error.code).toBe("POOL_TIMEOUT");
    expect(error.message).toContain("shop: 2");
    await driver.rollback("shop", first.sessionId);
    await driver.rollback("shop", second.sessionId);
    idle(driver);
  });

  test("a resource waiting on its own quota does not hold back another resource", async () => {
    const driver = startDriver(`${family.url}?acquireTimeout=2000`);
    const first = await driver.begin("shop", undefined);
    const second = await driver.begin("shop", undefined);
    const third = driver.begin("shop", undefined);
    const startedAt = performance.now();
    const other = await driver.begin("bank", undefined);
    expect(performance.now() - startedAt).toBeLessThan(500);
    await driver.rollback("bank", other.sessionId);
    await driver.rollback("shop", first.sessionId);
    await driver.rollback("shop", (await third).sessionId);
    await driver.rollback("shop", second.sessionId);
    idle(driver);
  });

  test("two sessions locking the same row with FOR UPDATE run one after the other", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const a = (await driver.begin("a", undefined)).sessionId;
    const b = (await driver.begin("b", undefined)).sessionId;
    const lock = `SELECT balance FROM ${TABLE} WHERE id = ? FOR UPDATE`;
    await driver.sessionQuery("a", a, lock, [1], 1, undefined);
    let bRead: number | null = null;
    const waiting = driver.sessionQuery("b", b, lock, [1], 1, undefined).then((result) => {
      bRead = Number(result.rows[0]?.balance);
    });
    await Bun.sleep(300);
    expect(bRead).toBeNull();
    await driver.sessionQuery("a", a, `UPDATE ${TABLE} SET balance = balance - 10 WHERE id = ?`, [1], 1, undefined);
    await driver.commit("a", a);
    await waiting;
    expect(bRead === 90).toBe(true);
    await driver.commit("b", b);
    idle(driver);
  });

  test("isolation REPEATABLE READ keeps its snapshot; the default level sees new commits", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const read = `SELECT balance FROM ${TABLE} WHERE id = ?`;
    const snapshot = (await driver.begin("shop", { isolation: "REPEATABLE READ" })).sessionId;
    const fresh = (await driver.begin("bank", undefined)).sessionId;
    await driver.sessionQuery("shop", snapshot, read, [1], 1, undefined);
    await driver.sessionQuery("bank", fresh, read, [1], 1, undefined);
    await oracle.rows(`UPDATE ${TABLE} SET balance = 7 WHERE id = ?`, [1]);
    const again = await driver.sessionQuery("shop", snapshot, read, [1], 1, undefined);
    const seen = await driver.sessionQuery("bank", fresh, read, [1], 1, undefined);
    expect(Number(again.rows[0]?.balance)).toBe(100);
    expect(Number(seen.rows[0]?.balance)).toBe(7);
    await driver.commit("shop", snapshot);
    await driver.commit("bank", fresh);
  });

  test("readOnly refuses writes", async () => {
    await reset([1, 100]);
    const driver = startDriver(family.url);
    const { sessionId } = await driver.begin("shop", { readOnly: true });
    const error = await failure(
      driver.sessionQuery("shop", sessionId, `UPDATE ${TABLE} SET balance = 0 WHERE id = ?`, [1], 1, undefined),
    );
    expect(error.details.dbCode !== undefined || error.details.sqlState !== undefined).toBe(true);
    await driver.rollback("shop", sessionId);
    expect(await balance(1)).toBe(100);
    idle(driver);
  });
});
