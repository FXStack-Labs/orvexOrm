// driver/tests/unit/statement-guard.test.ts
// A pooled connection is shared by every resource (ADR 0006): statements that would keep
// a transaction or a lock open are refused, and statements that change the session make
// the pool drop the connection after use.

import { describe, expect, test } from "bun:test";
import { DriverError } from "../../src/protocol/envelope";
import { altersSession, assertPoolSafe, leadingKeyword } from "../../src/statement-guard";

function codeOf(run: () => unknown): string {
  try {
    run();
  } catch (error) {
    return error instanceof DriverError ? error.code : "not a DriverError";
  }
  return "no error";
}

describe("leadingKeyword", () => {
  test.each([
    ["  SELECT 1", "select"],
    ["/* a */ -- b\n# c\nStart transaction", "start"],
    ["(SELECT 1)", ""],
    ["", ""],
  ])("%p → %p", (sql, keyword) => {
    expect(leadingKeyword(sql)).toBe(keyword);
  });
});

describe("assertPoolSafe", () => {
  test.each([
    "START TRANSACTION",
    "begin",
    "BEGIN WORK",
    "Commit",
    "ROLLBACK",
    "SAVEPOINT s1",
    "RELEASE SAVEPOINT s1",
    "XA START 'x'",
    "LOCK TABLES t WRITE",
    "UNLOCK TABLES",
    "/* hidden */ START TRANSACTION",
    "END",
    "ABORT",
    "LOCK TABLE t IN ACCESS EXCLUSIVE MODE",
    "PREPARE TRANSACTION 'x'",
  ])("refuses %p with STATEMENT_UNSUPPORTED", (sql) => {
    expect(codeOf(() => assertPoolSafe(sql))).toBe("STATEMENT_UNSUPPORTED");
  });

  test.each([
    "SELECT 'BEGIN'",
    "UPDATE t SET `lock` = 1",
    "INSERT INTO commits (id) VALUES (?)",
    "WITH x AS (SELECT 1) SELECT * FROM x",
  ])("accepts %p", (sql) => {
    expect(() => assertPoolSafe(sql)).not.toThrow();
  });

  test("the message names no value and points to batch", () => {
    try {
      assertPoolSafe("START TRANSACTION");
    } catch (error) {
      expect((error as DriverError).message).toContain("batch");
    }
  });
});

describe("altersSession", () => {
  test.each([
    "SET @a = 1",
    "set names latin1",
    "SET SESSION sql_mode = ''",
    "USE other_db",
    "CREATE TEMPORARY TABLE tmp (id INT)",
    "PREPARE s FROM 'SELECT 1'",
    "SELECT GET_LOCK('job', 10)",
    "DO get_lock ( 'job' , 0 )",
    "CREATE TEMP TABLE tmp (id int)",
    "CREATE GLOBAL TEMPORARY TABLE tmp (id int)",
    "CREATE LOCAL TEMP TABLE tmp (id int)",
    "SELECT pg_advisory_lock(1)",
    "SELECT pg_try_advisory_lock_shared(1)",
    "SELECT set_config('search_path', 'x', false)",
    "RESET search_path",
    "DISCARD ALL",
    "LISTEN chan",
    "DECLARE c CURSOR WITH HOLD FOR SELECT 1",
  ])("%p changes the session", (sql) => {
    expect(altersSession(sql)).toBe(true);
  });

  test.each([
    "SELECT 1",
    "INSERT INTO t (a) VALUES (?)",
    "CREATE TABLE t (id INT)",
    "UPDATE t SET target = 1",
    "SELECT pg_advisory_xact_lock(1)",
  ])("%p does not", (sql) => {
    expect(altersSession(sql)).toBe(false);
  });
});
