// driver/tests/integration/pool.test.ts
// J4 against real servers: the driver (pool, breaker, batch, shutdown) through its public
// methods, as the exports call it. Local URLs in clear text, remote over TLS for one server.

import { afterEach, beforeAll, describe, expect, test } from "bun:test";
import { createServer, type Server as NetServer, connect as netConnect } from "node:net";
import mysql from "mysql2/promise";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import type { DriverError } from "../../src/protocol/envelope";
import { silentLogger } from "../support/fake-pool-connection";
import {
  assertServersUp,
  CA,
  DATABASE,
  DOCKER_DIR,
  defaultUser,
  localUrl,
  MYSQL84,
  remoteUrl,
  type Server,
  TLS_SERVERS,
} from "./servers";

beforeAll(assertServersUp);

const drivers: Driver[] = [];

afterEach(() => {
  for (const driver of drivers.splice(0)) driver.shutdown();
});

function startDriver(url: string, convars: Record<string, string> = {}): Driver {
  const values: Record<string, string> = { orvex_connection_string: url, ...convars };
  const config = loadDriverConfig((name) => values[name] ?? "");
  const driver = new Driver(config, { logger: silentLogger, resourceDir: DOCKER_DIR });
  driver.start();
  drivers.push(driver);
  return driver;
}

function oracle(server: Server): Promise<mysql.Connection> {
  const who = defaultUser(server);
  return mysql.createConnection({
    host: "127.0.0.1",
    port: server.localPort,
    user: who.user,
    password: who.password,
    database: DATABASE,
  });
}

/** CURRENT_USER() is user@host; PROCESSLIST.USER is the bare name. */
async function sessionsOf(connection: mysql.Connection, user: string): Promise<number> {
  const [rows] = await connection.execute(
    "SELECT COUNT(*) AS n FROM information_schema.PROCESSLIST WHERE USER = ? AND ID <> CONNECTION_ID()",
    [user],
  );
  return Number((rows as Array<{ n: number }>)[0]?.n ?? 0);
}

async function errorOf(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    return error as DriverError;
  }
  throw new Error("expected a failure");
}

describe.each(TLS_SERVERS)("$service", (server) => {
  const url = localUrl(server, defaultUser(server));

  test("query binds params and reports info once connected", async () => {
    const driver = startDriver(url);
    const result = await driver.query("res", "SELECT ? AS a, ? AS b", [41, "x"], 2, undefined);
    expect(result.rows).toEqual([{ a: 41, b: "x" }]);
    expect(driver.info()).toMatchObject({ dialect: "mysql", flavor: server.flavor, ready: true, tls: false });
    expect((await driver.ping()).latencyMs).toBeGreaterThanOrEqual(0);
  });

  test("10 workers x 100 queries: the pool comes back to rest within its size", async () => {
    const driver = startDriver(url);
    const worker = async (id: number) => {
      for (let i = 0; i < 100; i += 1) {
        const { rows } = await driver.query(`res${id}`, "SELECT ? AS v", [i], 1, undefined);
        expect(rows[0]?.v).toBe(i);
      }
    };
    await Promise.all(Array.from({ length: 10 }, (_, id) => worker(id)));
    const pool = driver.stats().pool;
    expect(pool).toMatchObject({ busy: 0, waiting: 0, opening: 0 });
    expect(pool?.open).toBeLessThanOrEqual(10);
    expect(driver.stats().counters.queries).toBe(1000);
  });

  test("batch: an error at the 3rd query reports index 3 and writes nothing", async () => {
    const check = await oracle(server);
    try {
      await check.query("DROP TABLE IF EXISTS pool_batch");
      await check.query("CREATE TABLE pool_batch (id INT PRIMARY KEY)");
      const driver = startDriver(url);
      const error = await errorOf(
        driver.batch(
          "res",
          [
            { sql: "INSERT INTO pool_batch (id) VALUES (?)", params: [1], n: 1 },
            { sql: "INSERT INTO pool_batch (id) VALUES (?)", params: [2], n: 1 },
            { sql: "INSERT INTO pool_batch (id) VALUES (?)", params: [1], n: 1 },
          ],
          undefined,
        ),
      );
      expect(error.code).toBe("UNIQUE_VIOLATION");
      expect(error.details.index).toBe(3);
      const [rows] = await check.query("SELECT COUNT(*) AS n FROM pool_batch");
      expect(Number((rows as Array<{ n: number }>)[0]?.n)).toBe(0);

      const ok = await driver.batch(
        "res",
        [
          { sql: "INSERT INTO pool_batch (id) VALUES (?)", params: [1], n: 1 },
          { sql: "INSERT INTO pool_batch (id) VALUES (?)", params: [2], n: 1 },
        ],
        undefined,
      );
      expect(ok.results.map((result) => result.affectedRows)).toEqual([1, 1]);
      expect(driver.stats().pool).toMatchObject({ busy: 0 });
    } finally {
      await check.query("DROP TABLE IF EXISTS pool_batch");
      await check.end();
    }
  });

  test("a timed-out query is killed on the server and its connection is reused", async () => {
    const driver = startDriver(`${url}?poolSize=1`, { orvex_query_timeout: "60000" });
    const before = await driver.query("res", "SELECT CONNECTION_ID() AS id", [], 0, undefined);
    const error = await errorOf(driver.query("res", "SELECT SLEEP(5)", [], 0, { timeoutMs: 300 }));
    expect(error.code).toBe("QUERY_TIMEOUT");
    const after = await driver.query("res", "SELECT CONNECTION_ID() AS id", [], 0, undefined);
    expect(after.rows[0]?.id).toBe(before.rows[0]?.id);
    expect(driver.stats().pool).toMatchObject({ open: 1 });
    const check = await oracle(server);
    try {
      const [running] = await check.query(
        "SELECT COUNT(*) AS n FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT SLEEP%'",
      );
      expect(Number((running as Array<{ n: number }>)[0]?.n)).toBe(0);
    } finally {
      await check.end();
    }
  });

  test("a resource cannot leave a transaction open for the next one on the shared pool", async () => {
    const check = await oracle(server);
    try {
      await check.query("DROP TABLE IF EXISTS pool_session");
      await check.query("CREATE TABLE pool_session (id INT PRIMARY KEY)");
      const driver = startDriver(`${url}?poolSize=1`);
      const refused = await errorOf(driver.query("res_a", "START TRANSACTION", [], 0, undefined));
      expect(refused.code).toBe("STATEMENT_UNSUPPORTED");

      // SET changes the session: that connection is dropped, so autocommit never stays off.
      await driver.query("res_a", "SET autocommit = 0", [], 0, undefined);
      await driver.query("res_a", "INSERT INTO pool_session (id) VALUES (?)", [1], 1, undefined);
      await driver.query("res_b", "INSERT INTO pool_session (id) VALUES (?)", [2], 1, undefined);

      const [rows] = await check.query("SELECT id FROM pool_session ORDER BY id");
      expect((rows as Array<{ id: number }>).map((row) => row.id)).toEqual([1, 2]);
      const { rows: mode } = await driver.query("res_b", "SELECT @@autocommit AS ac", [], 0, undefined);
      expect(Number(mode[0]?.ac)).toBe(1);
    } finally {
      await check.query("DROP TABLE IF EXISTS pool_session");
      await check.end();
    }
  });

  test("a batch statement with an implicit commit is reported, not passed off as rolled back", async () => {
    const check = await oracle(server);
    try {
      await check.query("DROP TABLE IF EXISTS pool_implicit");
      await check.query("DROP TABLE IF EXISTS pool_implicit_ddl");
      await check.query("CREATE TABLE pool_implicit (id INT PRIMARY KEY)");
      const driver = startDriver(url);
      const error = await errorOf(
        driver.batch(
          "res",
          [
            { sql: "INSERT INTO pool_implicit (id) VALUES (?)", params: [1], n: 1 },
            { sql: "CREATE TABLE pool_implicit_ddl (id INT)", params: [], n: 0 },
            { sql: "INSERT INTO pool_implicit (id) VALUES (?)", params: [2], n: 1 },
          ],
          undefined,
        ),
      );
      expect(error.code).toBe("COMMIT_UNKNOWN");
      expect(error.message).toContain("query 2");
      const [rows] = await check.query("SELECT id FROM pool_implicit ORDER BY id");
      expect((rows as Array<{ id: number }>).map((row) => row.id)).toEqual([1]);
    } finally {
      await check.query("DROP TABLE IF EXISTS pool_implicit");
      await check.query("DROP TABLE IF EXISTS pool_implicit_ddl");
      await check.end();
    }
  });
});

describe("restarts and shutdown", () => {
  test("20 start/stop cycles leave no connection behind on the server", async () => {
    const check = await oracle(MYSQL84);
    const user = defaultUser(MYSQL84).user;
    try {
      const before = await sessionsOf(check, user);
      for (let cycle = 0; cycle < 20; cycle += 1) {
        const driver = startDriver(localUrl(MYSQL84, defaultUser(MYSQL84)));
        await Promise.all([1, 2, 3].map((v) => driver.query("res", "SELECT ? AS v", [v], 1, undefined)));
        driver.shutdown();
      }
      await Bun.sleep(500);
      expect(await sessionsOf(check, user)).toBe(before);
    } finally {
      await check.end();
    }
  });

  test("a query waiting for a connection gets POOL_CLOSED at shutdown", async () => {
    const driver = startDriver(`${localUrl(MYSQL84, defaultUser(MYSQL84))}?poolSize=1`);
    const slow = driver.query("res", "SELECT SLEEP(1)", [], 0, undefined).catch((error: DriverError) => error);
    await Bun.sleep(100);
    const waiting = driver.query("res", "SELECT 1", [], 0, undefined);
    driver.shutdown();
    expect((await errorOf(waiting)).code).toBe("POOL_CLOSED");
    await slow;
  });
});

describe("boot wait", () => {
  let proxy: NetServer | undefined;

  afterEach(() => {
    proxy?.close();
    proxy = undefined;
  });

  /** A port that accepts nothing for `delayMs`, then forwards to the server. */
  function delayedProxy(port: number, target: number, delayMs: number): void {
    setTimeout(() => {
      proxy = createServer((client) => {
        const upstream = netConnect({ host: "127.0.0.1", port: target });
        client.pipe(upstream).pipe(client);
        client.on("error", () => upstream.destroy());
        upstream.on("error", () => client.destroy());
      });
      proxy.listen(port, "127.0.0.1");
    }, delayMs);
  }

  test("a database that starts after the driver: the first query waits and succeeds", async () => {
    const port = 33190;
    const who = defaultUser(MYSQL84);
    delayedProxy(port, MYSQL84.localPort, 2500);
    const driver = startDriver(
      `mysql://${who.user}:${encodeURIComponent(who.password)}@127.0.0.1:${port}/${DATABASE}`,
      { orvex_boot_wait_ms: "20000" },
    );
    const { rows } = await driver.query("res", "SELECT 1 AS one", [], 0, undefined);
    expect(rows).toEqual([{ one: 1 }]);
    expect(driver.info().ready).toBe(true);
  }, 30_000);

  test("past the boot wait, a database that never comes fails with its connection error", async () => {
    // Some loopback ports drop SYNs (WSL forwarding), others refuse: both end the wait in time.
    const driver = startDriver("mysql://nobody:pw@127.0.0.1:33191/none", { orvex_boot_wait_ms: "1500" });
    const startedAt = performance.now();
    const error = await errorOf(driver.query("res", "SELECT 1", [], 0, undefined));
    expect(["CONNECT_FAILED", "CONNECT_TIMEOUT"]).toContain(error.code);
    expect(performance.now() - startedAt).toBeLessThan(3000);
  }, 10_000);
});

describe("remote over TLS", () => {
  test("verify-ca with the test CA works through the pool", async () => {
    const server = MYSQL84;
    const driver = startDriver(remoteUrl(server, defaultUser(server), `sslmode=verify-ca&${CA}`));
    const { rows } = await driver.query("res", "SELECT 1 AS one", [], 0, undefined);
    expect(rows).toEqual([{ one: 1 }]);
    expect(driver.info().tls).toBe(true);
  });
});
