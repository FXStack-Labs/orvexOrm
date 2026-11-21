// driver/tests/conformance/errors.test.ts
// Every SQL error code provoked on every server (plan §2.4), through both protocols where
// the statement allows it. The message never carries the offending value.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import type { MysqlConnection } from "../../src/mysql/connection";
import { assertServersUp, codeOf, errorOf, type Oracle, openDriver, openOracle, SERVERS, setup } from "./support";

const SECRET = "sentinel-value@example.com";

beforeAll(assertServersUp);

describe.each(SERVERS)("$service", (server) => {
  let driver: MysqlConnection;
  let other: MysqlConnection;
  let oracle: Oracle;

  beforeAll(async () => {
    oracle = await openOracle(server);
    await setup(
      oracle,
      "DROP TABLE IF EXISTS conf_child",
      "DROP TABLE IF EXISTS conf_parent",
      "DROP PROCEDURE IF EXISTS conf_rows",
      `CREATE TABLE conf_parent (
        id INT PRIMARY KEY, email VARCHAR(100) NOT NULL, short VARCHAR(3), small TINYINT, n INT,
        CONSTRAINT conf_parent_email_key UNIQUE (email),
        CONSTRAINT conf_positive CHECK (n IS NULL OR n > 0)
      ) CHARACTER SET utf8mb4`,
      `CREATE TABLE conf_child (
        id INT PRIMARY KEY, parent_id INT,
        CONSTRAINT conf_child_parent_fk FOREIGN KEY (parent_id) REFERENCES conf_parent (id)
      )`,
      `INSERT INTO conf_parent (id, email) VALUES (1, '${SECRET}'), (2, 'b@example.com')`,
      "INSERT INTO conf_child VALUES (1, 1)",
      "CREATE PROCEDURE conf_rows() SELECT 1",
    );
    driver = await openDriver(server);
    other = await openDriver(server);
  });

  afterAll(async () => {
    driver?.close();
    other?.close();
    await oracle?.end();
  });

  test("UNIQUE_VIOLATION names the constraint, not the value", async () => {
    const error = await errorOf(driver.query("INSERT INTO conf_parent (id, email) VALUES (?, ?)", [3, SECRET]));
    expect(error.code).toBe("UNIQUE_VIOLATION");
    expect(error.details.constraint).toBe("conf_parent_email_key");
    expect(error.message).not.toContain(SECRET);
    expect(error.details.dbMessage).toContain(SECRET);
    expect(error.details.sqlState).toBe("23000");
  });

  test("UNIQUE_VIOLATION on the primary key names PRIMARY on every server", async () => {
    const error = await errorOf(
      driver.query("INSERT INTO conf_parent (id, email) VALUES (?, ?)", [1, "dup@example.com"]),
    );
    expect(error.code).toBe("UNIQUE_VIOLATION");
    expect(error.details.constraint).toBe("PRIMARY");
  });

  test("FOREIGN_KEY_VIOLATION, both directions", async () => {
    const insert = await errorOf(driver.query("INSERT INTO conf_child VALUES (?, ?)", [2, 99]));
    expect(insert.code).toBe("FOREIGN_KEY_VIOLATION");
    expect(insert.details.constraint).toBe("conf_child_parent_fk");
    expect(await codeOf(driver.query("DELETE FROM conf_parent WHERE id = 1"))).toBe("FOREIGN_KEY_VIOLATION");
  });

  test("NOT_NULL_VIOLATION", async () => {
    expect(await codeOf(driver.query("INSERT INTO conf_parent (id, email) VALUES (?, ?)", [4, null]))).toBe(
      "NOT_NULL_VIOLATION",
    );
    expect(await codeOf(driver.query("INSERT INTO conf_parent (id) VALUES (5)"))).toBe("NOT_NULL_VIOLATION");
  });

  test("CHECK_VIOLATION (3819 on MySQL, 4025 on MariaDB)", async () => {
    const error = await errorOf(driver.query("INSERT INTO conf_parent (id, email, n) VALUES (?, ?, ?)", [6, "c", -1]));
    expect(error.code).toBe("CHECK_VIOLATION");
    expect(error.details.dbCode).toBe(server.flavor === "mysql" ? 3819 : 4025);
    expect(error.details.constraint).toBe("conf_positive");
  });

  test("DATA_TOO_LONG, OUT_OF_RANGE, INVALID_VALUE (strict mode)", async () => {
    expect(await codeOf(driver.query("UPDATE conf_parent SET short = ? WHERE id = 2", ["abcdef"]))).toBe(
      "DATA_TOO_LONG",
    );
    expect(await codeOf(driver.query("UPDATE conf_parent SET small = ? WHERE id = 2", [1000]))).toBe("OUT_OF_RANGE");
    expect(await codeOf(driver.query("UPDATE conf_parent SET n = ? WHERE id = 2", ["abc"]))).toBe("INVALID_VALUE");
  });

  test("SYNTAX_ERROR; several statements in one call are refused and none runs", async () => {
    expect(await codeOf(driver.query("SELEC 1"))).toBe("SYNTAX_ERROR");
    expect(await codeOf(driver.query("SELECT 1; SELECT 2"))).toBe("SYNTAX_ERROR");
    expect(await codeOf(driver.query("SELECT ?; DROP TABLE conf_child", [1]))).toBe("SYNTAX_ERROR");
    expect(await codeOf(driver.query("DELETE FROM conf_child; DROP TABLE conf_child"))).toBe("SYNTAX_ERROR");
    expect((await driver.query("SELECT COUNT(*) AS n FROM conf_child")).rows).toEqual([{ n: 1 }]);
  });

  test("UNDEFINED_TABLE, UNDEFINED_COLUMN, DUPLICATE_OBJECT", async () => {
    expect(await codeOf(driver.query("SELECT * FROM conf_missing WHERE id = ?", [1]))).toBe("UNDEFINED_TABLE");
    expect(await codeOf(driver.query("SELECT missing FROM conf_parent"))).toBe("UNDEFINED_COLUMN");
    expect(await codeOf(driver.query("CREATE TABLE conf_parent (id INT)"))).toBe("DUPLICATE_OBJECT");
    expect(await codeOf(driver.query("ALTER TABLE conf_parent ADD COLUMN email INT"))).toBe("DUPLICATE_OBJECT");
  });

  test("PERMISSION_DENIED outside the granted database", async () => {
    expect(await codeOf(driver.query("SELECT user FROM mysql.user"))).toBe("PERMISSION_DENIED");
  });

  test("STATEMENT_UNSUPPORTED: a procedure returning rows (several results)", async () => {
    expect(await codeOf(driver.query("CALL conf_rows()"))).toBe("STATEMENT_UNSUPPORTED");
    expect((await driver.query("SELECT 1 AS one")).rows).toEqual([{ one: 1 }]);
  });

  test("LOCK_TIMEOUT (1205; 3572 for NOWAIT on MySQL)", async () => {
    await driver.query("START TRANSACTION");
    await driver.query("SELECT id FROM conf_parent WHERE id = ? FOR UPDATE", [2]);
    await other.query("SET SESSION innodb_lock_wait_timeout = 1");
    const waited = await errorOf(other.query("UPDATE conf_parent SET n = 1 WHERE id = ?", [2]));
    expect(waited).toMatchObject({ code: "LOCK_TIMEOUT", details: { retryable: true } });
    const nowait = await errorOf(other.query("SELECT id FROM conf_parent WHERE id = ? FOR UPDATE NOWAIT", [2]));
    expect(nowait.code).toBe("LOCK_TIMEOUT");
    expect(nowait.details.dbCode).toBe(server.flavor === "mysql" ? 3572 : 1205);
    await driver.query("ROLLBACK");
  });

  test("DEADLOCK: one of two crossed transactions is rolled back", async () => {
    for (const connection of [driver, other]) {
      await connection.query("SET SESSION innodb_lock_wait_timeout = 20");
      await connection.query("START TRANSACTION");
    }
    await driver.query("UPDATE conf_parent SET n = 1 WHERE id = ?", [1]);
    await other.query("UPDATE conf_parent SET n = 1 WHERE id = ?", [2]);
    const first = codeOf(driver.query("UPDATE conf_parent SET n = 2 WHERE id = ?", [2]));
    await Bun.sleep(200);
    const second = codeOf(other.query("UPDATE conf_parent SET n = 2 WHERE id = ?", [1]));
    const codes = await Promise.all([first, second]);
    expect(codes.sort()).toEqual(["DEADLOCK", "no error"]);
    await driver.query("ROLLBACK");
    await other.query("ROLLBACK");
  });
});
