// driver/tests/conformance/pg-errors.test.ts
// Every stable error code PostgreSQL can give, provoked on PostgreSQL 14 and 17 (plan
// §2.4), the 42P18 cases (a parameter whose type the server cannot infer, and the cast that
// fixes it), the aborted transaction (TX_ABORTED) and deadlock / lock timeout.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import type { PostgresConnection } from "../../src/postgres/connection";
import { PG_SERVERS } from "../integration/pg-servers";
import { assertPgServersUp, codeOf, errorOf, openPgDriver, openPgOracle, type PgOracle, pgSetup } from "./pg-support";

beforeAll(assertPgServersUp);

describe.each(PG_SERVERS)("$service", (server) => {
  let driver: PostgresConnection;
  let oracle: PgOracle;

  beforeAll(async () => {
    oracle = await openPgOracle(server);
    await pgSetup(
      oracle,
      "DROP TABLE IF EXISTS conf_err_child",
      "DROP TABLE IF EXISTS conf_err",
      `CREATE TABLE conf_err (id int PRIMARY KEY, email varchar(8) UNIQUE, n int NOT NULL DEFAULT 0,
        small smallint, CONSTRAINT conf_err_n_positive CHECK (n >= 0))`,
      "CREATE TABLE conf_err_child (id int PRIMARY KEY, parent int REFERENCES conf_err (id))",
      "INSERT INTO conf_err (id, email) VALUES (1, 'a@b')",
    );
    driver = await openPgDriver(server);
  });

  afterAll(async () => {
    driver?.close();
    await pgSetup(oracle, "DROP TABLE IF EXISTS conf_err_child", "DROP TABLE IF EXISTS conf_err");
    await oracle?.end();
  });

  test.each([
    ["UNIQUE_VIOLATION", "INSERT INTO conf_err (id, email) VALUES (?, ?)", [2, "a@b"]],
    ["UNIQUE_VIOLATION", "INSERT INTO conf_err (id) VALUES (?)", [1]],
    ["FOREIGN_KEY_VIOLATION", "INSERT INTO conf_err_child VALUES (?, ?)", [1, 99]],
    ["NOT_NULL_VIOLATION", "INSERT INTO conf_err (id, n) VALUES (?, NULL)", [3]],
    ["CHECK_VIOLATION", "INSERT INTO conf_err (id, n) VALUES (?, ?)", [4, -1]],
    ["DATA_TOO_LONG", "INSERT INTO conf_err (id, email) VALUES (?, ?)", [5, "much-too-long@example.org"]],
    ["OUT_OF_RANGE", "INSERT INTO conf_err (id, small) VALUES (?, ?)", [6, 70000]],
    ["INVALID_VALUE", "SELECT ?::int AS v", ["abc"]],
    ["INVALID_VALUE", "SELECT 1 / 0 AS v", []],
    ["SYNTAX_ERROR", "SELEC 1", []],
    ["UNDEFINED_TABLE", "SELECT * FROM conf_missing", []],
    ["UNDEFINED_COLUMN", "SELECT missing FROM conf_err", []],
    ["DUPLICATE_OBJECT", "CREATE TABLE conf_err (id int)", []],
    ["PERMISSION_DENIED", "SELECT * FROM pg_authid", []],
    ["SYNTAX_ERROR", "SELECT 1 FROM conf_err WHERE n = email AND id = ?", [1]],
  ] as const)("%s: %s", async (code, sql, params) => {
    expect(await codeOf(driver.query(sql, [...params]))).toBe(code);
    expect(driver.state).toBe("idle");
  });

  test("the constraint name comes from the server, the values stay out of the message", async () => {
    const error = await errorOf(driver.query("INSERT INTO conf_err (id, email) VALUES (?, ?)", [7, "a@b"]));
    expect(error.details).toMatchObject({ constraint: "conf_err_email_key", sqlState: "23505", retryable: false });
    expect(error.message).toBe("duplicate value on constraint conf_err_email_key (SQLSTATE 23505)");
    expect(JSON.stringify(error.details)).not.toContain("a@b");
  });

  describe("42P18: a parameter the server cannot type", () => {
    test("? IS NULL is SYNTAX_ERROR with a cast hint", async () => {
      const error = await errorOf(driver.query("SELECT 1 AS v WHERE ? IS NULL", [null]));
      expect(error.code).toBe("SYNTAX_ERROR");
      expect(error.details.sqlState).toBe("42P18");
      expect(error.message).toContain("CAST(? AS");
    });

    // PostgreSQL 10+ types an untyped parameter of the select list as text: no error, but a
    // number comes back as a string. The PostgreSQL dialect casts such parameters (J7).
    test("SELECT ? is read back as text", async () => {
      expect((await driver.query("SELECT ? AS v", [5])).rows).toEqual([{ v: "5" }]);
    });

    test("COALESCE(?, col) takes the column type: no error", async () => {
      const { rows } = await driver.query("SELECT COALESCE(?, n) AS v FROM conf_err WHERE id = 1", [null]);
      expect(rows).toEqual([{ v: 0 }]);
    });

    test.each([
      ["SELECT CAST(? AS int) AS v", [5], [{ v: 5 }]],
      ["SELECT 1 AS v WHERE CAST(? AS text) IS NULL", [null], [{ v: 1 }]],
      ["SELECT COALESCE(CAST(? AS int), 3) AS v", [null], [{ v: 3 }]],
    ] as const)("with a cast: %s", async (sql, params, rows) => {
      expect((await driver.query(sql, [...params])).rows).toEqual([...rows]);
    });
  });

  test("after an error in a transaction block, TX_ABORTED until ROLLBACK", async () => {
    const lone = await openPgDriver(server);
    try {
      await lone.query("BEGIN");
      expect(await codeOf(lone.query("SELECT 1 / 0"))).toBe("INVALID_VALUE");
      expect(lone.txStatus).toBe("E");
      expect(lone.holdsTransaction).toBe(true);
      expect(await codeOf(lone.query("SELECT 1"))).toBe("TX_ABORTED");
      await lone.query("ROLLBACK");
      expect(lone.txStatus).toBe("I");
      expect((await lone.query("SELECT 1 AS v")).rows).toEqual([{ v: 1 }]);
    } finally {
      lone.close();
    }
  });

  test("deadlock: DEADLOCK, retryable", async () => {
    await pgSetup(oracle, "INSERT INTO conf_err (id) VALUES (100), (101) ON CONFLICT DO NOTHING");
    const first = await openPgDriver(server);
    const second = await openPgDriver(server);
    try {
      await first.query("BEGIN");
      await second.query("BEGIN");
      await first.query("UPDATE conf_err SET n = 1 WHERE id = 100");
      await second.query("UPDATE conf_err SET n = 1 WHERE id = 101");
      const blocked = first.query("UPDATE conf_err SET n = 2 WHERE id = 101").then(
        () => "no error",
        (error: { code: string }) => error.code,
      );
      const crossing = second.query("UPDATE conf_err SET n = 2 WHERE id = 100").then(
        () => "no error",
        (error: { code: string }) => error.code,
      );
      const codes = await Promise.all([blocked, crossing]);
      expect(codes.sort()).toEqual(["DEADLOCK", "no error"]);
    } finally {
      first.close();
      second.close();
    }
  });

  test("lock not acquired within lock_timeout: LOCK_TIMEOUT", async () => {
    const holder = await openPgDriver(server);
    const waiter = await openPgDriver(server);
    try {
      await holder.query("BEGIN");
      await holder.query("SELECT * FROM conf_err WHERE id = 1 FOR UPDATE");
      await waiter.query("BEGIN");
      await waiter.query("SET LOCAL lock_timeout = '100ms'");
      expect(await codeOf(waiter.query("SELECT * FROM conf_err WHERE id = 1 FOR UPDATE"))).toBe("LOCK_TIMEOUT");
      expect(await codeOf(waiter.query("SELECT * FROM conf_err WHERE id = 1 FOR UPDATE NOWAIT"))).toBe("TX_ABORTED");
    } finally {
      holder.close();
      waiter.close();
    }
  });
});
