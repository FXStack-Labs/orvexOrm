// driver/tests/unit/batch.test.ts

import { describe, expect, test } from "bun:test";
import { type BatchConnection, runBatch } from "../../src/batch";
import type { ConnectionState, MysqlQueryResult, QueryOptions } from "../../src/mysql/connection";
import { DriverError } from "../../src/protocol/envelope";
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
    expect(connection.sent).toEqual(["START TRANSACTION", "INSERT a", "INSERT b", "INSERT c", "ROLLBACK"]);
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
    const connection = new ScriptedConnection((sql) => {
      if (sql === "INSERT a") throw new Error("secret-value");
      return OK;
    });
    const error = await failureOf(runBatch(connection, queries("INSERT a"), {}));
    expect(error).toMatchObject({ code: "INTERNAL_ERROR", details: { index: 1 } });
    expect(error.message).not.toContain("secret-value");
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
