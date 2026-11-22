// driver/tests/unit/session/sessions.test.ts
// Interactive sessions (ADR 0006) on fake pinned connections: begin/query/commit/rollback,
// owner checks, one query at a time, aborted sessions, expiry, quotas, consumer stop.

import { afterEach, describe, expect, test } from "bun:test";
import { DriverError } from "../../../src/protocol/envelope";
import { SessionRegistry } from "../../../src/session/sessions";
import { sleep } from "../../support/fake-pool-connection";
import { type FakeHost, failure, fakeHost } from "../../support/fake-session-host";

const registries: SessionRegistry<never>[] = [];

afterEach(() => {
  for (const registry of registries.splice(0)) registry.closeAll();
});

function setup(overrides: Parameters<typeof fakeHost>[0] = {}): { host: FakeHost; sessions: SessionRegistry<never> } {
  const host = fakeHost(overrides);
  const sessions = new SessionRegistry(host) as unknown as SessionRegistry<never>;
  registries.push(sessions);
  return { host, sessions };
}

async function open(sessions: SessionRegistry<never>, owner = "shop", options?: unknown): Promise<string> {
  return (await sessions.begin(owner, options)).sessionId;
}

describe("begin / query / commit", () => {
  test("a session pins one connection until commit, then gives it back", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions);
    expect(id).toMatch(/^[0-9a-f-]{36}$/);
    await sessions.query("shop", id, "SELECT ?", [1], 1, undefined);
    expect(host.busy()).toBe(1);
    expect(sessions.stats()).toMatchObject({ open: 1, pinned: 1, byResource: { shop: 1 } });
    expect(await sessions.commit("shop", id)).toEqual({});
    expect(host.created[0]?.sql()).toEqual(["START TRANSACTION", "SELECT ?", "COMMIT"]);
    expect(host.busy()).toBe(0);
    expect(sessions.stats()).toMatchObject({ open: 0, pinned: 0 });
  });

  test("rollback is idempotent: the second one reports alreadyClosed", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions);
    expect(await sessions.rollback("shop", id)).toEqual({ alreadyClosed: false });
    expect(await sessions.rollback("shop", id)).toEqual({ alreadyClosed: true });
    expect(host.created[0]?.sql()).toEqual(["START TRANSACTION", "ROLLBACK"]);
    expect((await failure(sessions.commit("shop", id))).code).toBe("SESSION_NOT_FOUND");
  });

  test("an unknown id is SESSION_NOT_FOUND, an id of another resource SESSION_FOREIGN", async () => {
    const { sessions } = setup();
    expect((await failure(sessions.query("shop", "nope", "SELECT 1", [], 0, undefined))).code).toBe(
      "SESSION_NOT_FOUND",
    );
    const id = await open(sessions);
    expect((await failure(sessions.query("bank", id, "SELECT 1", [], 0, undefined))).code).toBe("SESSION_FOREIGN");
    expect((await failure(sessions.commit("bank", id))).code).toBe("SESSION_FOREIGN");
    expect((await failure(sessions.rollback("bank", id))).code).toBe("SESSION_FOREIGN");
    // The foreign calls did not touch the owner's session.
    await sessions.query("shop", id, "SELECT 1", [], 0, undefined);
    await sessions.commit("shop", id);
    expect((await failure(sessions.rollback("bank", id))).code).toBe("SESSION_FOREIGN");
  });

  test("isolation and read-only options open the transaction with them (MySQL and PostgreSQL)", async () => {
    const mysql = setup();
    await open(mysql.sessions, "shop", { isolation: "serializable", readOnly: true });
    expect(mysql.host.created[0]?.sql()).toEqual([
      "SET TRANSACTION ISOLATION LEVEL SERIALIZABLE",
      "START TRANSACTION READ ONLY",
    ]);
    const pg = setup({ dialect: "postgres" });
    await open(pg.sessions, "shop", { isolation: "REPEATABLE READ", readOnly: true });
    expect(pg.host.created[0]?.sql()).toEqual(["START TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY"]);
  });

  test("invalid begin options are PARAMS_INVALID and pin nothing", async () => {
    const { host, sessions } = setup();
    for (const options of [{ isolation: "CHAOS" }, { readOnly: "yes" }, { timeoutMs: 0 }, { other: 1 }, "x"]) {
      expect((await failure(sessions.begin("shop", options))).code).toBe("PARAMS_INVALID");
    }
    expect(host.created).toHaveLength(0);
  });

  test("a failing START TRANSACTION gives the connection back and opens no session", async () => {
    const { host, sessions } = setup();
    host.acquire = async () => {
      const lease = await fakeHost().acquire();
      lease.connection.answer = () => new DriverError("DB_ERROR", "no", { dbCode: 1 });
      host.created.push(lease.connection);
      return lease;
    };
    expect((await failure(sessions.begin("shop", undefined))).code).toBe("DB_ERROR");
    expect(host.released).toHaveLength(1);
    expect(sessions.stats().open).toBe(0);
  });
});

describe("one query at a time, aborted sessions", () => {
  test("a concurrent call is SESSION_BUSY and does not disturb the running query", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions);
    const connection = host.created[0];
    if (connection === undefined) throw new Error("no connection");
    connection.hold = true;
    const running = sessions.query("shop", id, "SELECT SLEEP(1)", [], 0, undefined);
    expect((await failure(sessions.query("shop", id, "SELECT 2", [], 0, undefined))).code).toBe("SESSION_BUSY");
    expect((await failure(sessions.commit("shop", id))).code).toBe("SESSION_BUSY");
    connection.finish();
    await running;
    await sessions.commit("shop", id);
  });

  test("after an error only rollback is accepted (TX_ABORTED), on every database", async () => {
    for (const dialect of ["mysql", "postgres"] as const) {
      const { host, sessions } = setup({ dialect });
      const id = await open(sessions);
      const connection = host.created[0];
      if (connection === undefined) throw new Error("no connection");
      connection.answer = (sql) =>
        sql.startsWith("INSERT") ? new DriverError("UNIQUE_VIOLATION", "dup", { dbCode: 1062 }) : { ...okRows() };
      expect((await failure(sessions.query("shop", id, "INSERT INTO t VALUES (1)", [], 0, undefined))).code).toBe(
        "UNIQUE_VIOLATION",
      );
      expect((await failure(sessions.query("shop", id, "SELECT 1", [], 0, undefined))).code).toBe("TX_ABORTED");
      expect((await failure(sessions.commit("shop", id))).code).toBe("TX_ABORTED");
      expect(await sessions.rollback("shop", id)).toEqual({ alreadyClosed: false });
      expect(connection.sql()).toEqual(["START TRANSACTION", "INSERT INTO t VALUES (1)", "ROLLBACK"]);
    }
  });

  test("transaction control inside a session is refused and aborts it", async () => {
    const { sessions } = setup();
    const id = await open(sessions);
    for (const sql of ["COMMIT", "rollback", "SAVEPOINT a", "LOCK TABLES t WRITE"]) {
      const sid = sql === "COMMIT" ? id : await open(sessions, `r${sql.length}`);
      const owner = sql === "COMMIT" ? "shop" : `r${sql.length}`;
      expect((await failure(sessions.query(owner, sid, sql, [], 0, undefined))).code).toBe("STATEMENT_UNSUPPORTED");
      expect((await failure(sessions.query(owner, sid, "SELECT 1", [], 0, undefined))).code).toBe("TX_ABORTED");
      await sessions.rollback(owner, sid);
    }
  });

  test("a statement that changes the session makes the connection be destroyed at the end", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions);
    await sessions.query("shop", id, "SET @a = 1", [], 0, undefined);
    await sessions.commit("shop", id);
    expect(host.created[0]?.destroyed).toBe(true);
    expect(host.released).toHaveLength(1);
  });

  test("losing the connection during COMMIT is COMMIT_UNKNOWN and ends the session", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions);
    const connection = host.created[0];
    if (connection === undefined) throw new Error("no connection");
    connection.answer = (sql) =>
      sql === "COMMIT" ? new DriverError("CONNECTION_LOST", "gone", { retryable: true }) : okRows();
    expect((await failure(sessions.commit("shop", id))).code).toBe("COMMIT_UNKNOWN");
    expect(connection.destroyed).toBe(true);
    expect(sessions.stats().pinned).toBe(0);
    expect(await sessions.rollback("shop", id)).toEqual({ alreadyClosed: true });
  });

  test("a server error answering COMMIT ends the session, rolled back", async () => {
    const { host, sessions } = setup({ dialect: "postgres" });
    const id = await open(sessions);
    const connection = host.created[0];
    if (connection === undefined) throw new Error("no connection");
    connection.answer = (sql) =>
      sql === "COMMIT" ? new DriverError("SERIALIZATION_FAILURE", "retry", { sqlState: "40001" }) : okRows();
    expect((await failure(sessions.commit("shop", id))).code).toBe("SERIALIZATION_FAILURE");
    expect(sessions.stats().open).toBe(0);
  });
});

describe("time limit", () => {
  test("an idle session past its time limit is rolled back; commit is SESSION_EXPIRED", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions, "shop", { timeoutMs: 20 });
    await sleep(40);
    expect(host.created[0]?.sql()).toEqual(["START TRANSACTION", "ROLLBACK"]);
    expect(host.busy()).toBe(0);
    expect((await failure(sessions.commit("shop", id))).code).toBe("SESSION_EXPIRED");
    expect((await failure(sessions.query("shop", id, "SELECT 1", [], 0, undefined))).code).toBe("SESSION_EXPIRED");
    expect(await sessions.rollback("shop", id)).toEqual({ alreadyClosed: true });
  });

  test("a running query is interrupted at the time limit and its caller gets SESSION_EXPIRED", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions, "shop", { timeoutMs: 20 });
    const connection = host.created[0];
    if (connection === undefined) throw new Error("no connection");
    connection.hold = true;
    const error = await failure(sessions.query("shop", id, "SELECT SLEEP(60)", [], 0, undefined));
    expect(error.code).toBe("SESSION_EXPIRED");
    await sleep(5);
    expect(connection.sql()).toEqual(["START TRANSACTION", "SELECT SLEEP(60)", "ROLLBACK"]);
    expect(host.busy()).toBe(0);
  });

  test("a query never gets more time than the session has left", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions, "shop", { timeoutMs: 1000 });
    await sessions.query("shop", id, "SELECT 1", [], 0, { timeoutMs: 5000 });
    const timeout = host.created[0]?.sent[1]?.options.timeoutMs ?? 0;
    expect(timeout).toBeGreaterThan(0);
    expect(timeout).toBeLessThanOrEqual(1000);
  });

  test("timeoutMs is capped by orvex_transaction_timeout", async () => {
    const { sessions } = setup({
      limits: { total: 8, perResource: 2, acquireTimeoutMs: 50, transactionTimeoutMs: 30, queryTimeoutMs: 60_000 },
    });
    const id = await open(sessions, "shop", { timeoutMs: 100_000 });
    await sleep(60);
    expect((await failure(sessions.commit("shop", id))).code).toBe("SESSION_EXPIRED");
  });
});

describe("quotas", () => {
  test("a third session of one resource waits, then fails with POOL_TIMEOUT naming the open sessions", async () => {
    const { sessions } = setup();
    await open(sessions, "shop");
    await open(sessions, "shop");
    await open(sessions, "bank");
    const error = await failure(sessions.begin("shop", undefined));
    expect(error.code).toBe("POOL_TIMEOUT");
    expect(error.message).toContain("shop: 2");
    expect(error.message).toContain("bank: 1");
  });

  test("a waiting begin gets the slot freed by a commit", async () => {
    const { host, sessions } = setup({
      limits: {
        total: 8,
        perResource: 2,
        acquireTimeoutMs: 1000,
        transactionTimeoutMs: 30_000,
        queryTimeoutMs: 60_000,
      },
    });
    const first = await open(sessions);
    await open(sessions);
    const third = sessions.begin("shop", undefined);
    await sleep(5);
    await sessions.commit("shop", first);
    expect((await third).sessionId).toMatch(/-/);
    expect(host.created).toHaveLength(3);
  });

  test("the sessions of all resources stay below poolSize - 2", async () => {
    const { sessions } = setup({
      limits: { total: 2, perResource: 2, acquireTimeoutMs: 20, transactionTimeoutMs: 30_000, queryTimeoutMs: 60_000 },
    });
    await open(sessions, "a");
    await open(sessions, "b");
    expect((await failure(sessions.begin("c", undefined))).code).toBe("POOL_TIMEOUT");
  });

  test("no session at all when the pool is too small", async () => {
    const { sessions } = setup({
      limits: { total: 0, perResource: 2, acquireTimeoutMs: 20, transactionTimeoutMs: 30_000, queryTimeoutMs: 60_000 },
    });
    const error = await failure(sessions.begin("a", undefined));
    expect(error.code).toBe("POOL_BUSY");
    expect(error.message).toContain("poolSize");
  });
});

describe("resource stop", () => {
  test("stopping a consumer rolls back its sessions at once and leaves the others", async () => {
    const { host, sessions } = setup();
    const mine = await open(sessions, "shop");
    const other = await open(sessions, "bank");
    sessions.releaseOwner("shop");
    await sleep(1);
    expect(host.created[0]?.sql()).toEqual(["START TRANSACTION", "ROLLBACK"]);
    expect(sessions.stats()).toMatchObject({ open: 1, byResource: { bank: 1 } });
    expect((await failure(sessions.commit("shop", mine))).code).toBe("SESSION_EXPIRED");
    await sessions.commit("bank", other);
  });

  test("a consumer stopped during a query: the query is interrupted, then rolled back", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions, "shop");
    const connection = host.created[0];
    if (connection === undefined) throw new Error("no connection");
    connection.hold = true;
    const running = failure(sessions.query("shop", id, "SELECT SLEEP(60)", [], 0, undefined));
    sessions.releaseOwner("shop");
    expect((await running).code).toBe("SESSION_EXPIRED");
    await sleep(1);
    expect(connection.sql()).toEqual(["START TRANSACTION", "SELECT SLEEP(60)", "ROLLBACK"]);
    expect(host.busy()).toBe(0);
  });

  test("closeAll destroys every pinned connection synchronously", async () => {
    const { host, sessions } = setup();
    await open(sessions, "shop");
    await open(sessions, "bank");
    sessions.closeAll();
    expect(host.created.every((connection) => connection.destroyed)).toBe(true);
    expect(sessions.stats().open).toBe(0);
    expect((await failure(sessions.begin("shop", undefined))).code).toBe("POOL_CLOSED");
  });
});

describe("random scenarios", () => {
  test("10 000 random scenarios leave nothing pinned", async () => {
    const { host, sessions } = setup({
      limits: { total: 8, perResource: 2, acquireTimeoutMs: 5, transactionTimeoutMs: 30_000, queryTimeoutMs: 60_000 },
    });
    let seed = 42;
    const random = (n: number): number => {
      seed = (seed * 1_103_515_245 + 12_345) % 2_147_483_648;
      return seed % n;
    };
    for (let round = 0; round < 10_000; round += 1) {
      const owner = `r${random(3)}`;
      const begun = await sessions.begin(owner, { timeoutMs: 1 + random(3) }).catch(() => null);
      if (begun === null) continue;
      const id = begun.sessionId;
      const step = random(5);
      if (step === 0) await sessions.commit(owner, id).catch(() => null);
      else if (step === 1) await sessions.rollback(owner, id);
      else if (step === 2) {
        const connection = host.created.at(-1);
        if (connection !== undefined) connection.answer = () => new DriverError("DB_ERROR", "x", { dbCode: 1 });
        await sessions.query(owner, id, "SELECT 1", [], 0, undefined).catch(() => null);
        await sessions.rollback(owner, id);
      } else if (step === 3) sessions.releaseOwner(owner);
      else await sleep(4); // expiry
    }
    await sleep(10);
    expect(sessions.stats()).toMatchObject({ open: 0, pinned: 0 });
    expect(host.busy()).toBe(0);
  }, 60_000);
});

function okRows() {
  return { rows: [], affectedRows: 0, changedRows: 0, insertId: null, warnings: 0 };
}
