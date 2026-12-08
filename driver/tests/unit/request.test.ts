// driver/tests/unit/request.test.ts
// Validation of what the bridge receives besides params: SQL text, query options, batches.

import { describe, expect, test } from "bun:test";
import { DriverError } from "../../src/protocol/envelope";
import { MAX_BATCH_SIZE, MAX_TIMEOUT_MS, readBatch, readQueryOptions, readSql } from "../../src/request";

function codeOf(run: () => unknown): string {
  try {
    run();
  } catch (error) {
    return error instanceof DriverError ? error.code : "not a DriverError";
  }
  return "no error";
}

describe("readSql", () => {
  test("accepts a non-empty string", () => {
    expect(readSql("SELECT 1")).toBe("SELECT 1");
  });

  test("refuses a NUL character without repeating the SQL", () => {
    expect(codeOf(() => readSql("SELECT 1\0; DROP TABLE t"))).toBe("PARAMS_INVALID");
    try {
      readSql("SELECT 'secret'\0");
    } catch (error) {
      expect((error as DriverError).message).not.toContain("secret");
    }
  });

  test.each([undefined, null, "", "   ", 42, {}])("refuses %p with PARAMS_INVALID", (raw) => {
    expect(codeOf(() => readSql(raw))).toBe("PARAMS_INVALID");
  });
});

describe("readQueryOptions", () => {
  test("defaults: no columns, the convar timeout", () => {
    expect(readQueryOptions(undefined, 60_000)).toEqual({ columns: false, insertIdColumn: null, timeoutMs: 60_000 });
  });

  test("an empty Lua table arrives as an empty array and means no option", () => {
    expect(readQueryOptions([], 5000)).toEqual({ columns: false, insertIdColumn: null, timeoutMs: 5000 });
  });

  test("reads columns, insertIdColumn and timeoutMs", () => {
    expect(readQueryOptions({ columns: true, insertIdColumn: "id", timeoutMs: 1500 }, 60_000)).toEqual({
      columns: true,
      insertIdColumn: "id",
      timeoutMs: 1500,
    });
  });

  test("options can lower the convar timeout, never raise it", () => {
    expect(readQueryOptions({ timeoutMs: 1000 }, 60_000).timeoutMs).toBe(1000);
    expect(readQueryOptions({ timeoutMs: 120_000 }, 60_000).timeoutMs).toBe(60_000);
  });

  test("with the convar at 0 (no limit), options are capped at one day", () => {
    expect(readQueryOptions({ timeoutMs: MAX_TIMEOUT_MS * 2 }, 0).timeoutMs).toBe(MAX_TIMEOUT_MS);
    expect(readQueryOptions({ timeoutMs: 5000 }, 0).timeoutMs).toBe(5000);
  });

  test("keeps the convar value 0 (no limit) when the call gives no timeout", () => {
    expect(readQueryOptions(undefined, 0).timeoutMs).toBe(0);
  });

  test.each([
    [{ timeoutMs: 0 }, "0 is refused through opts"],
    [{ timeoutMs: -5 }, "negative"],
    [{ timeoutMs: 1.5 }, "not an integer"],
    [{ timeoutMs: "100" }, "a string"],
    [{ columns: "yes" }, "columns not a boolean"],
    [{ insertIdColumn: 3 }, "insertIdColumn not a string"],
    [{ insertIdColumn: "" }, "empty insertIdColumn"],
    [{ unknown: true }, "an unknown option"],
    ["fast", "not a table"],
  ])("refuses %p (%s)", (raw) => {
    expect(codeOf(() => readQueryOptions(raw, 60_000))).toBe("PARAMS_INVALID");
  });
});

describe("readBatch", () => {
  test("reads each query with its params against its own n", () => {
    const batch = readBatch([
      { sql: "INSERT INTO t (a) VALUES (?)", params: [1], n: 1 },
      { sql: "UPDATE t SET a = ? WHERE b = ?", params: { 2: "x" }, n: 2, insertIdColumn: "id" },
      { sql: "DELETE FROM t", n: 0 },
    ]);
    expect(batch).toEqual([
      { sql: "INSERT INTO t (a) VALUES (?)", params: [1], insertIdColumn: null },
      { sql: "UPDATE t SET a = ? WHERE b = ?", params: [null, "x"], insertIdColumn: "id" },
      { sql: "DELETE FROM t", params: [], insertIdColumn: null },
    ]);
  });

  test("an empty Lua table is an empty batch", () => {
    expect(readBatch([])).toEqual([]);
  });

  test("an invalid query names its 1-based index", () => {
    try {
      readBatch([
        { sql: "SELECT 1", n: 0 },
        { sql: "", n: 0 },
      ]);
      throw new Error("expected PARAMS_INVALID");
    } catch (error) {
      expect(error).toMatchObject({ code: "PARAMS_INVALID", details: { index: 2 } });
    }
  });

  test("a transaction-control query is refused with its index (the batch is the transaction)", () => {
    try {
      readBatch([{ sql: "INSERT INTO t VALUES (1)" }, { sql: "COMMIT" }]);
      throw new Error("expected a failure");
    } catch (error) {
      expect(error).toMatchObject({ code: "STATEMENT_UNSUPPORTED", details: { index: 2 } });
    }
  });

  test.each(["LOCK TABLES t WRITE", "BEGIN"])(
    "%p is refused with a batch's own advice, not « through batch »",
    (sql) => {
      try {
        readBatch([{ sql }]);
        throw new Error("expected a failure");
      } catch (error) {
        expect(error).toMatchObject({ code: "STATEMENT_UNSUPPORTED", details: { index: 1 } });
        const { message } = error as Error;
        expect(message.startsWith("batch query 1: ")).toBe(true);
        expect(message).toContain("inside a batch");
        expect(message).not.toContain("through batch");
      }
    },
  );

  test("invalid params name the query index, not the param position", () => {
    // The nested table is param 2 of query 1: the two numbers differ.
    try {
      readBatch([{ sql: "SELECT ?, ?", params: [1, { nested: true }], n: 2 }]);
      throw new Error("expected PARAMS_INVALID");
    } catch (error) {
      expect(error).toMatchObject({ code: "PARAMS_INVALID", details: { index: 1 } });
      expect((error as Error).message).toContain("query 1");
    }
  });

  test.each([undefined, "x", { sql: "SELECT 1" }])("refuses a batch that is not a list: %p", (raw) => {
    expect(codeOf(() => readBatch(raw))).toBe("PARAMS_INVALID");
  });

  test("accepts exactly MAX_BATCH_SIZE queries, refuses one more", () => {
    const queries = Array.from({ length: MAX_BATCH_SIZE }, () => ({ sql: "SELECT 1", n: 0 }));
    expect(readBatch(queries)).toHaveLength(MAX_BATCH_SIZE);
    expect(codeOf(() => readBatch([...queries, { sql: "SELECT 1", n: 0 }]))).toBe("PARAMS_INVALID");
  });
});
