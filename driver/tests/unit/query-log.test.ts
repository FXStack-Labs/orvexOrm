// driver/tests/unit/query-log.test.ts
// The Studio query log: off until started, bounded to its capacity, newest first, SQL cut,
// never a param, cleared on stop and when its lifetime is over.

import { describe, expect, test } from "bun:test";
import { QUERY_LOG_CAPACITY, QUERY_LOG_SQL_CHARS, QueryLog } from "../../src/query-log";

function clock(start = 1000) {
  let now = start;
  return {
    now: () => now,
    advance: (ms: number) => {
      now += ms;
    },
  };
}

const ENTRY = { resource: "es_extended", sql: "SELECT * FROM users WHERE id = ?", durationMs: 3.25, rows: 1 };

describe("QueryLog", () => {
  test("records nothing until started", () => {
    const log = new QueryLog(clock().now, () => 1_700_000_000_000);
    log.record(ENTRY);
    expect(log.active).toBe(false);
    expect(log.entries()).toEqual([]);
  });

  test("once started, keeps the resource, the SQL, the duration and the row count, newest first", () => {
    const time = clock();
    let wall = 1_700_000_000_000;
    const log = new QueryLog(time.now, () => wall);
    log.start(60_000);
    log.record(ENTRY);
    wall += 5;
    log.record({
      ...ENTRY,
      resource: "qbx_core",
      sql: "UPDATE players SET money = ? WHERE id = ?",
      rows: 0,
      affectedRows: 1,
    });
    expect(log.entries()).toEqual([
      {
        at: 1_700_000_000_005,
        resource: "qbx_core",
        sql: "UPDATE players SET money = ? WHERE id = ?",
        durationMs: 3.3,
        rows: 0,
        affectedRows: 1,
        error: null,
      },
      {
        at: 1_700_000_000_000,
        resource: "es_extended",
        sql: "SELECT * FROM users WHERE id = ?",
        durationMs: 3.3,
        rows: 1,
        affectedRows: null,
        error: null,
      },
    ]);
  });

  test("keeps a failed call with its stable code only", () => {
    const log = new QueryLog(clock().now, () => 0);
    log.start(60_000);
    log.record({ resource: "res", sql: "INSERT INTO t VALUES (?)", durationMs: 1, error: "UNIQUE_VIOLATION" });
    expect(log.entries()[0]).toMatchObject({ rows: null, error: "UNIQUE_VIOLATION" });
  });

  test(`keeps only the latest ${QUERY_LOG_CAPACITY} entries`, () => {
    const log = new QueryLog(clock().now, () => 0);
    log.start(60_000);
    for (let index = 1; index <= QUERY_LOG_CAPACITY + 20; index += 1) {
      log.record({ ...ENTRY, sql: `SELECT ${index}` });
    }
    const entries = log.entries();
    expect(entries.length).toBe(QUERY_LOG_CAPACITY);
    expect(entries[0]?.sql).toBe(`SELECT ${QUERY_LOG_CAPACITY + 20}`);
    expect(entries.at(-1)?.sql).toBe("SELECT 21");
  });

  test("collapses whitespace and cuts the SQL", () => {
    const log = new QueryLog(clock().now, () => 0);
    log.start(60_000);
    log.record({ ...ENTRY, sql: `  SELECT\n\t  1  ${"x".repeat(QUERY_LOG_SQL_CHARS * 4)}` });
    const sql = log.entries()[0]?.sql ?? "";
    expect(sql.startsWith("SELECT 1 xxx")).toBe(true);
    expect(sql.length).toBe(QUERY_LOG_SQL_CHARS);
  });

  test("stop forgets every entry and records nothing more", () => {
    const log = new QueryLog(clock().now, () => 0);
    log.start(60_000);
    log.record(ENTRY);
    log.stop();
    log.record(ENTRY);
    expect(log.active).toBe(false);
    expect(log.entries()).toEqual([]);
  });

  test("a start clears what an earlier session kept", () => {
    const log = new QueryLog(clock().now, () => 0);
    log.start(60_000);
    log.record(ENTRY);
    log.start(60_000);
    expect(log.entries()).toEqual([]);
  });

  test("turns itself off and forgets everything when its lifetime is over", () => {
    const time = clock();
    const log = new QueryLog(time.now, () => 0);
    log.start(1000);
    log.record(ENTRY);
    time.advance(1000);
    expect(log.active).toBe(false);
    expect(log.entries()).toEqual([]);
    log.record(ENTRY);
    expect(log.entries()).toEqual([]);
  });

  test("refuses a lifetime that is not a positive integer", () => {
    const log = new QueryLog(clock().now, () => 0);
    for (const lifetime of [0, -1, 1.5, Number.NaN, "60000", undefined]) {
      expect(() => log.start(lifetime)).toThrow(expect.objectContaining({ code: "PARAMS_INVALID" }));
    }
    expect(log.active).toBe(false);
  });
});
