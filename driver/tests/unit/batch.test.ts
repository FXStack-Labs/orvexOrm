// driver/tests/unit/batch.test.ts

import { describe, expect, test } from "bun:test";
import { type BatchConnection, runBatch as runBatchOn } from "../../src/batch";
import type { ConnectionState, MysqlQueryResult, QueryOptions } from "../../src/mysql/connection";
import { DriverError, type ErrorCode } from "../../src/protocol/envelope";
import type { BatchQuery } from "../../src/request";

type Step = (sql: string, options: QueryOptions) => MysqlQueryResult | DriverError | Promise<MysqlQueryResult>;

const OK: MysqlQueryResult = { rows: [], affectedRows: 1, changedRows: 1, insertId: null, warnings: 0 };

/** Bytes a scripted row counts toward maxResultBytes. */
const ROW_BYTES = 10;

class ScriptedConnection implements BatchConnection {
  state: ConnectionState = "idle";
  destroyed = false;
  holdsTransaction = false;
  lastResultBytes = 0;
  readonly sent: string[] = [];
  readonly options: QueryOptions[] = [];

  constructor(private readonly step: Step = () => OK) {}

  async query(sql: string, _params: unknown = [], options: QueryOptions = {}): Promise<MysqlQueryResult> {
    this.sent.push(sql);
    this.options.push(options);
    const outcome = await this.step(sql, options);
    if (outcome instanceof DriverError) throw outcome;
    if (sql === "START TRANSACTION") this.holdsTransaction = true;
    if (sql === "COMMIT" || sql === "ROLLBACK") this.holdsTransaction = false;
    const { limits } = options;
    if (limits !== undefined && outcome.rows.length > limits.maxRows) {
      throw new DriverError("RESULT_TOO_LARGE", `more than ${limits.maxRows} rows`);
    }
    this.lastResultBytes = outcome.rows.length * ROW_BYTES;
    return outcome;
  }

  destroy(): void {
    this.destroyed = true;
    this.state = "closed";
  }
}

/** The scripted connection answers as MySQL does; the PostgreSQL cases call runBatchOn. */
function runBatch(connection: BatchConnection, list: readonly BatchQuery[], options: QueryOptions) {
  return runBatchOn(connection, list, options, "mysql");
}

function queries(...sql: string[]): BatchQuery[] {
  return sql.map((text) => ({ sql: text, params: [], insertIdColumn: null }));
}

async function failureOf(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    return error as DriverError;
  }
  throw new Error("expected a failure");
}

const DUPLICATE = new DriverError("UNIQUE_VIOLATION", "duplicate value on constraint users_email", {
  dbCode: 1062,
  dbMessage: "Duplicate entry 'a@b.c' for key 'users_email'",
});

describe("runBatch", () => {
  test("runs every query between START TRANSACTION and COMMIT, with one result each", async () => {
    const connection = new ScriptedConnection();
    const results = await runBatch(connection, queries("INSERT a", "INSERT b"), {});
    expect(connection.sent).toEqual(["START TRANSACTION", "INSERT a", "INSERT b", "COMMIT"]);
    expect(results).toHaveLength(2);
    expect(results[0]).toMatchObject({ affectedRows: 1 });
    expect(typeof results[0]?.durationMs).toBe("number");
  });

  test("a failing 3rd query rolls back and reports index 3 with its code", async () => {
    const connection = new ScriptedConnection((sql) => (sql === "INSERT c" ? DUPLICATE : OK));
    const error = await failureOf(runBatch(connection, queries("INSERT a", "INSERT b", "INSERT c", "INSERT d"), {}));
    expect(error).toMatchObject({ code: "UNIQUE_VIOLATION", details: { index: 3, dbCode: 1062 } });
    // DO 0 reads the transaction state again (an ERR packet has none): still held, so ROLLBACK.
    expect(connection.sent).toEqual(["START TRANSACTION", "INSERT a", "INSERT b", "INSERT c", "DO 0", "ROLLBACK"]);
    expect(connection.destroyed).toBe(false);
  });

  test("a timed-out query destroys the connection instead of sending ROLLBACK (the server rolls back)", async () => {
    const connection = new ScriptedConnection((sql) => {
      if (sql !== "SLOW") return OK;
      connection.state = "cancelling";
      return new DriverError("QUERY_TIMEOUT", "query timed out after 50 ms", { retryable: true });
    });
    const error = await failureOf(runBatch(connection, queries("INSERT a", "SLOW"), { timeoutMs: 50 }));
    expect(error).toMatchObject({ code: "QUERY_TIMEOUT", details: { index: 2 } });
    expect(connection.sent).not.toContain("DO 0");
    expect(connection.sent).not.toContain("ROLLBACK");
    expect(connection.destroyed).toBe(true);
  });

  test("a failing ROLLBACK destroys the connection", async () => {
    const connection = new ScriptedConnection((sql) => {
      if (sql === "INSERT a") return DUPLICATE;
      if (sql === "ROLLBACK") return new DriverError("CONNECTION_LOST", "gone", { retryable: true });
      return OK;
    });
    await failureOf(runBatch(connection, queries("INSERT a"), {}));
    expect(connection.destroyed).toBe(true);
  });

  test("losing the connection during COMMIT is COMMIT_UNKNOWN, not retryable", async () => {
    const connection = new ScriptedConnection((sql) =>
      sql === "COMMIT" ? new DriverError("CONNECTION_LOST", "gone", { retryable: true }) : OK,
    );
    const error = await failureOf(runBatch(connection, queries("INSERT a"), {}));
    expect(error.code).toBe("COMMIT_UNKNOWN");
    expect(error.details.retryable).toBe(false);
    expect(error.details.index).toBeUndefined();
    expect(connection.destroyed).toBe(true);
  });

  test("a server error on COMMIT means nothing was written: rolled back, error kept", async () => {
    const deadlock = new DriverError("DEADLOCK", "deadlock detected", { dbCode: 1213, retryable: true });
    const connection = new ScriptedConnection((sql) => (sql === "COMMIT" ? deadlock : OK));
    const error = await failureOf(runBatch(connection, queries("INSERT a"), {}));
    expect(error.code).toBe("DEADLOCK");
    expect(connection.sent.at(-1)).toBe("ROLLBACK");
  });

  test("an unexpected exception becomes INTERNAL_ERROR with its index, without its text", async () => {
    const thrown = new Error("secret-value");
    const connection = new ScriptedConnection((sql) => {
      if (sql === "INSERT a") throw thrown;
      return OK;
    });
    const error = await failureOf(runBatch(connection, queries("INSERT a"), {}));
    expect(error).toMatchObject({ code: "INTERNAL_ERROR", details: { index: 1 } });
    expect(error.message).not.toContain("secret-value");
    // Kept for the console line of the bridge only (never in the envelope).
    expect(error.cause).toBe(thrown);
  });

  test("a query that ends the transaction (implicit commit) stops the batch with COMMIT_UNKNOWN", async () => {
    const connection = new ScriptedConnection((sql) => {
      if (sql === "CREATE TABLE x (id INT)") connection.holdsTransaction = false;
      return OK;
    });
    const error = await failureOf(runBatch(connection, queries("INSERT a", "CREATE TABLE x (id INT)", "INSERT b"), {}));
    expect(error.code).toBe("COMMIT_UNKNOWN");
    expect(error.message).toContain("query 2");
    expect(error.details.index).toBeUndefined();
    expect(connection.sent).not.toContain("INSERT b");
    expect(connection.destroyed).toBe(false);
  });

  test("result limits apply to the whole batch: each query gets what is left", async () => {
    const twoRows: MysqlQueryResult = { ...OK, rows: [{ a: 1 }, { a: 2 }] };
    const connection = new ScriptedConnection(() => twoRows);
    const limits = { maxRows: 3, maxResultBytes: 1 << 20 };
    const error = await failureOf(runBatch(connection, queries("SELECT a", "SELECT b"), { limits }));
    expect(error).toMatchObject({ code: "RESULT_TOO_LARGE", details: { index: 2 } });
    expect(error.message).toContain("batch");
    expect(connection.options[2]?.limits).toEqual({ maxRows: 1, maxResultBytes: (1 << 20) - 2 * ROW_BYTES });
    expect(connection.sent.at(-1)).toBe("ROLLBACK");
  });

  test("the whole batch is bounded: past twice the query timeout, QUERY_TIMEOUT and rollback", async () => {
    const connection = new ScriptedConnection(async (sql) => {
      if (sql.startsWith("SLOW")) await Bun.sleep(80);
      return OK;
    });
    const error = await failureOf(
      runBatch(connection, queries("SLOW 1", "SLOW 2", "SLOW 3", "SLOW 4"), { timeoutMs: 100 }),
    );
    expect(error).toMatchObject({ code: "QUERY_TIMEOUT", details: { index: 4 } });
    const timeouts = connection.options.slice(1, 4).map((options) => options.timeoutMs ?? 0);
    expect(timeouts[0]).toBe(100);
    expect(timeouts[2]).toBeLessThan(100);
    expect(connection.sent).not.toContain("SLOW 4");
    expect(connection.sent.at(-1)).toBe("ROLLBACK");
  });

  test("without a query timeout (convar 0), the batch has no overall deadline", async () => {
    const connection = new ScriptedConnection();
    await runBatch(connection, queries("INSERT a"), { timeoutMs: 0 });
    expect(connection.options[1]?.timeoutMs).toBe(0);
  });
});

describe("runBatch: a failing statement that ended the transaction (MySQL / MariaDB)", () => {
  const CREATE = "CREATE TABLE t (id INT)";
  const EXISTS = new DriverError("DUPLICATE_OBJECT", "object already exists (server error 1050)", { dbCode: 1050 });

  /**
   * `failing` answers `error` after the server ended the transaction (a DDL commits first):
   * as on MySQL, the ERR carries no status, only the next OK (DO 0) shows it.
   */
  function endsTransaction(failing: string, error: DriverError): ScriptedConnection {
    let ended = false;
    const connection = new ScriptedConnection((sql) => {
      if (sql === failing) {
        ended = true;
        return error;
      }
      if (sql === "DO 0" && ended) connection.holdsTransaction = false;
      return OK;
    });
    return connection;
  }

  test("a DDL that fails after its implicit commit is COMMIT_UNKNOWN naming its query, as a DDL that succeeds", async () => {
    const connection = endsTransaction(CREATE, EXISTS);
    const error = await failureOf(runBatch(connection, queries("INSERT a", CREATE, "INSERT b"), {}));
    expect(error.code).toBe("COMMIT_UNKNOWN");
    expect(error.message).toContain("query 2");
    expect(error.details.index).toBeUndefined();
    expect(error.details.retryable).toBe(false);
    expect(connection.sent).toEqual(["START TRANSACTION", "INSERT a", CREATE, "DO 0"]);
    expect(connection.destroyed).toBe(false);
  });

  test.each([
    ["DEADLOCK", 1213],
    ["LOCK_TIMEOUT", 1205],
    ["SERIALIZATION_FAILURE", 1020],
  ] as const)("%s ends the transaction itself: no probe, its code and index kept", async (code, dbCode) => {
    const failure = new DriverError(code as ErrorCode, "rolled back", { dbCode, retryable: true });
    const connection = endsTransaction("INSERT b", failure);
    const error = await failureOf(runBatch(connection, queries("INSERT a", "INSERT b"), {}));
    expect(error).toMatchObject({ code, details: { index: 2, dbCode } });
    expect(connection.sent).toEqual(["START TRANSACTION", "INSERT a", "INSERT b", "ROLLBACK"]);
  });

  test("a DDL that waits too long for its lock has committed too: COMMIT_UNKNOWN, not LOCK_TIMEOUT", async () => {
    const waited = new DriverError("LOCK_TIMEOUT", "lock wait", { dbCode: 1205, retryable: true });
    const connection = endsTransaction(CREATE, waited);
    const error = await failureOf(runBatch(connection, queries("INSERT a", CREATE), {}));
    expect(error).toMatchObject({ code: "COMMIT_UNKNOWN", details: { retryable: false } });
  });

  test.each(["QUERY_TIMEOUT", "CONNECTION_LOST"] as const)("a DDL that ends in %s: COMMIT_UNKNOWN", async (code) => {
    const connection = new ScriptedConnection((sql) => {
      if (sql !== CREATE) return OK;
      connection.state = "cancelling";
      return new DriverError(code, "no answer", { retryable: true });
    });
    const error = await failureOf(runBatch(connection, queries("INSERT a", CREATE), {}));
    expect(error).toMatchObject({ code: "COMMIT_UNKNOWN", details: { retryable: false } });
    expect(connection.sent).not.toContain("COMMIT");
  });

  test("PostgreSQL runs DDL inside the transaction: its timeout keeps its own code", async () => {
    const connection = new ScriptedConnection((sql) => {
      if (sql !== CREATE) return OK;
      connection.state = "cancelling";
      return new DriverError("QUERY_TIMEOUT", "no answer", { retryable: true });
    });
    const error = await failureOf(runBatchOn(connection, queries("INSERT a", CREATE), {}, "postgres"));
    expect(error.code).toBe("QUERY_TIMEOUT");
  });

  test("an error that is not a server answer is not probed", async () => {
    const lost = new DriverError("CONNECTION_LOST", "gone", { retryable: true });
    const connection = endsTransaction("INSERT a", lost);
    const error = await failureOf(runBatch(connection, queries("INSERT a"), {}));
    expect(error).toMatchObject({ code: "CONNECTION_LOST", details: { index: 1 } });
    expect(connection.sent).not.toContain("DO 0");
  });

  test("a server error that leaves the connection closed is not probed", async () => {
    const closing = new DriverError("DB_ERROR", "server shutdown in progress (server error 1053)", { dbCode: 1053 });
    const connection = new ScriptedConnection((sql) => {
      if (sql !== "INSERT a") return OK;
      connection.state = "closed";
      return closing;
    });
    await failureOf(runBatch(connection, queries("INSERT a"), {}));
    expect(connection.sent).not.toContain("DO 0");
  });

  test("a probe that fails keeps the error of the query", async () => {
    const connection = new ScriptedConnection((sql) => {
      if (sql === CREATE) return EXISTS;
      if (sql === "DO 0") return new DriverError("CONNECTION_LOST", "gone", { retryable: true });
      return OK;
    });
    const error = await failureOf(runBatch(connection, queries("INSERT a", CREATE), {}));
    expect(error).toMatchObject({ code: "DUPLICATE_OBJECT", details: { index: 2, dbCode: 1050 } });
    expect(connection.sent).toEqual(["START TRANSACTION", "INSERT a", CREATE, "DO 0", "ROLLBACK"]);
  });

  test("PostgreSQL never commits implicitly: no probe, the error and its index kept", async () => {
    const pgExists = new DriverError("DUPLICATE_OBJECT", "object already exists", { sqlState: "42P07" });
    const connection = endsTransaction(CREATE, pgExists);
    const error = await failureOf(runBatchOn(connection, queries("INSERT a", CREATE), {}, "postgres"));
    expect(error).toMatchObject({ code: "DUPLICATE_OBJECT", details: { index: 2, sqlState: "42P07" } });
    expect(connection.sent).toEqual(["START TRANSACTION", "INSERT a", CREATE, "ROLLBACK"]);
  });
});
