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

describe("unexpected exception in a session query", () => {
  test("is INTERNAL_ERROR with a generic message, the original kept as its cause", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions);
    const thrown = new TypeError("secret-value");
    const connection = host.created[0];
    if (connection === undefined) throw new Error("no connection");
    connection.answer = () => {
      throw thrown;
    };
    const error = await failure(sessions.query("shop", id, "SELECT 1", [], 0, undefined));
    expect(error.code).toBe("INTERNAL_ERROR");
    expect(error.message).not.toContain("secret-value");
    expect(error.cause).toBe(thrown);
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
      // MySQL / MariaDB: DO 0 reads the transaction state again after the error (still held).
      const probe = dialect === "mysql" ? ["DO 0"] : [];
      expect(connection.sql()).toEqual(["START TRANSACTION", "INSERT INTO t VALUES (1)", ...probe, "ROLLBACK"]);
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
      limits: {
        total: 8,
        perResource: 2,
        acquireTimeoutMs: 50,
        maxWaiting: 1000,
        transactionTimeoutMs: 30,
        queryTimeoutMs: 60_000,
      },
    });
    const id = await open(sessions, "shop", { timeoutMs: 100_000 });
    await sleep(60);
    expect((await failure(sessions.commit("shop", id))).code).toBe("SESSION_EXPIRED");
  });
});

describe("quotas", () => {
  test("a third session of one resource waits, then fails with POOL_TIMEOUT naming its own sessions", async () => {
    const { sessions } = setup();
    await open(sessions, "shop");
    await open(sessions, "shop");
    await open(sessions, "bank");
    const error = await failure(sessions.begin("shop", undefined));
    expect(error.code).toBe("POOL_TIMEOUT");
    expect(error.message).toContain("shop: 2");
    expect(error.message).toContain("3 of 8 sessions open in all");
    expect(error.message).not.toContain("bank");
  });

  test("a waiting begin gets the slot freed by a commit", async () => {
    const { host, sessions } = setup({
      limits: {
        total: 8,
        perResource: 2,
        acquireTimeoutMs: 1000,
        maxWaiting: 1000,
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
      limits: {
        total: 2,
        perResource: 2,
        acquireTimeoutMs: 20,
        maxWaiting: 1000,
        transactionTimeoutMs: 30_000,
        queryTimeoutMs: 60_000,
      },
    });
    await open(sessions, "a");
    await open(sessions, "b");
    expect((await failure(sessions.begin("c", undefined))).code).toBe("POOL_TIMEOUT");
  });

  test("no session at all when the pool is too small", async () => {
    const { sessions } = setup({
      limits: {
        total: 0,
        perResource: 2,
        acquireTimeoutMs: 20,
        maxWaiting: 1000,
        transactionTimeoutMs: 30_000,
        queryTimeoutMs: 60_000,
      },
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

  // A stop raised by a script is confirmed later (driver/src/fivem/resource-stop.ts): the mark
  // taken at the stop says which sessions belonged to the instance that stopped.
  test("a confirmed marked stop rolls back the sessions held at the mark, not the ones opened after", async () => {
    const { host, sessions } = setup();
    const before = await open(sessions, "shop");
    const mark = sessions.markOwnerStop("shop");
    const after = await open(sessions, "shop"); // the restarted instance
    sessions.releaseMarked(mark);
    await sleep(1);
    expect(host.created[0]?.sql()).toEqual(["START TRANSACTION", "ROLLBACK"]);
    expect((await failure(sessions.commit("shop", before))).code).toBe("SESSION_EXPIRED");
    await sessions.commit("shop", after);
  });

  test("a begin still opening at the mark is undone once the stop is confirmed", async () => {
    const { sessions } = setup();
    const opening = sessions.begin("shop", undefined);
    sessions.releaseMarked(sessions.markOwnerStop("shop"));
    expect((await failure(opening)).code).toBe("SESSION_EXPIRED");
  });

  test("a confirmed marked stop drops the old instance's waiting begins, not the new instance's", async () => {
    const { host, sessions } = setup({
      limits: {
        total: 8,
        perResource: 1,
        acquireTimeoutMs: 1000,
        maxWaiting: 1000,
        transactionTimeoutMs: 30_000,
        queryTimeoutMs: 60_000,
      },
    });
    await open(sessions, "shop"); // holds the only slot of shop
    const oldWaiter = failure(sessions.begin("shop", undefined));
    const mark = sessions.markOwnerStop("shop");
    const newWaiter = sessions.begin("shop", undefined); // the restarted instance
    sessions.releaseMarked(mark);
    expect((await oldWaiter).code).toBe("SESSION_EXPIRED");
    const { sessionId } = await newWaiter; // got the slot the rolled-back session freed
    await sessions.commit("shop", sessionId);
    expect(host.created).toHaveLength(2); // the old waiter never took a connection
  });

  test("a mark never confirmed (a TriggerEvent) leaves every session and begin alone", async () => {
    const { sessions } = setup();
    const held = await open(sessions, "shop");
    const opening = sessions.begin("shop", undefined);
    sessions.markOwnerStop("shop");
    const { sessionId } = await opening;
    await sessions.commit("shop", held);
    await sessions.commit("shop", sessionId);
    expect(sessions.stats()).toMatchObject({ open: 0 });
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

function okRows() {
  return { rows: [], affectedRows: 0, changedRows: 0, insertId: null, warnings: 0 };
}

describe("a statement that ends the transaction (implicit commit, S5)", () => {
  test("is COMMIT_UNKNOWN, aborts the session and refuses the next queries", async () => {
    const { host, sessions } = setup();
    const id = await open(sessions);
    const connection = host.created[0];
    if (connection === undefined) throw new Error("no connection");
    connection.answer = (sql) => {
      if (sql.startsWith("ALTER")) connection.holdsTransaction = false;
      return { rows: [], affectedRows: 0, changedRows: 0, insertId: null, warnings: 0 };
    };
    await sessions.query("shop", id, "INSERT INTO t (a) VALUES (?)", [1], 1, undefined);
    const error = await failure(sessions.query("shop", id, "ALTER TABLE t ADD c INT", [], 0, undefined));
    expect(error.code).toBe("COMMIT_UNKNOWN");
    expect(error.details.retryable).toBe(false);
    expect((await failure(sessions.query("shop", id, "INSERT INTO t (a) VALUES (?)", [2], 1, undefined))).code).toBe(
      "TX_ABORTED",
    );
    expect(connection.sql()).toEqual(["START TRANSACTION", "INSERT INTO t (a) VALUES (?)", "ALTER TABLE t ADD c INT"]);
    expect(await sessions.rollback("shop", id)).toEqual({ alreadyClosed: false });
  });
});

describe("a failing statement that ended the transaction (MySQL / MariaDB)", () => {
  const INSERT = "INSERT INTO t (a) VALUES (?)";
  const CREATE = "CREATE TABLE t (id INT)";
  const EXISTS = new DriverError("DUPLICATE_OBJECT", "object already exists (server error 1050)", { dbCode: 1050 });

  /**
   * Opens a session whose `failing` statement answers `error` after the server ended the
   * transaction: as on MySQL, the ERR carries no status, only the next OK (DO 0) shows it.
   */
  async function sessionEndedBy(failing: string, error: DriverError, dialect: "mysql" | "postgres" = "mysql") {
    const { host, sessions } = setup({ dialect });
    const id = await open(sessions);
    const connection = host.created[0];
    if (connection === undefined) throw new Error("no connection");
    let ended = false;
    connection.answer = (sql) => {
      if (sql === failing) {
        ended = true;
        return error;
      }
      if (sql === "DO 0" && ended) connection.holdsTransaction = false;
      return okRows();
    };
    await sessions.query("shop", id, INSERT, [1], 1, undefined);
    return { sessions, id, connection };
  }

  test("a DDL that fails after its implicit commit is COMMIT_UNKNOWN, as a DDL that succeeds", async () => {
    const { sessions, id, connection } = await sessionEndedBy(CREATE, EXISTS);
    const error = await failure(sessions.query("shop", id, CREATE, [], 0, undefined));
    expect(error.code).toBe("COMMIT_UNKNOWN");
    expect(error.details.retryable).toBe(false);
    expect((await failure(sessions.query("shop", id, INSERT, [2], 1, undefined))).code).toBe("TX_ABORTED");
    expect(connection.sql()).toEqual(["START TRANSACTION", INSERT, CREATE, "DO 0"]);
    expect(await sessions.rollback("shop", id)).toEqual({ alreadyClosed: false });
  });

  test("an error that leaves the transaction held is probed and kept as it is", async () => {
    const duplicate = new DriverError("UNIQUE_VIOLATION", "duplicate value", { dbCode: 1062 });
    const { host, sessions } = setup();
    const id = await open(sessions);
    const connection = host.created[0];
    if (connection === undefined) throw new Error("no connection");
    connection.answer = (sql) => (sql === INSERT ? duplicate : okRows());
    expect((await failure(sessions.query("shop", id, INSERT, [1], 1, undefined))).code).toBe("UNIQUE_VIOLATION");
    expect(connection.sql()).toEqual(["START TRANSACTION", INSERT, "DO 0"]);
  });

  test("DEADLOCK ends the transaction itself: no probe, its code kept", async () => {
    const deadlock = new DriverError("DEADLOCK", "deadlock", { dbCode: 1213, retryable: true });
    const { sessions, id, connection } = await sessionEndedBy("UPDATE t SET a = 1", deadlock);
    expect((await failure(sessions.query("shop", id, "UPDATE t SET a = 1", [], 0, undefined))).code).toBe("DEADLOCK");
    expect(connection.sql()).not.toContain("DO 0");
  });

  test("PostgreSQL never commits implicitly: no probe, the error kept", async () => {
    const pgExists = new DriverError("DUPLICATE_OBJECT", "object already exists", { sqlState: "42P07" });
    const { sessions, id, connection } = await sessionEndedBy(CREATE, pgExists, "postgres");
    expect((await failure(sessions.query("shop", id, CREATE, [], 0, undefined))).code).toBe("DUPLICATE_OBJECT");
    expect(connection.sql()).not.toContain("DO 0");
  });
});
