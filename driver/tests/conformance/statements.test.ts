// driver/tests/conformance/statements.test.ts
// Prepared statement cache, OK packets (found rows, changed rows, 64-bit insert id) and
// result size limits on every server.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import type { MysqlConnection } from "../../src/mysql/connection";
import { assertServersUp, codeOf, type Oracle, openDriver, openOracle, SERVERS, setup } from "./support";

const CACHE_SIZE = 64;

beforeAll(assertServersUp);

async function preparedCount(oracle: Oracle): Promise<number> {
  const [rows] = await oracle.query("SHOW GLOBAL STATUS LIKE 'Prepared_stmt_count'");
  return Number((rows as Array<{ Value: string }>)[0]?.Value);
}

describe.each(SERVERS)("$service", (server) => {
  let driver: MysqlConnection;
  let oracle: Oracle;

  beforeAll(async () => {
    oracle = await openOracle(server);
    await setup(
      oracle,
      "DROP TABLE IF EXISTS conf_stmt",
      "CREATE TABLE conf_stmt (id BIGINT AUTO_INCREMENT PRIMARY KEY, v INT) AUTO_INCREMENT = 1152921504606846976",
      "DROP TABLE IF EXISTS conf_plain",
      "CREATE TABLE conf_plain (id INT PRIMARY KEY, v INT)",
      // Shared by the UPDATE, WITH, ALTER and result limit tests: each one runs alone (-t).
      "INSERT INTO conf_plain VALUES (1, 1), (2, 1), (3, 2)",
    );
    driver = await openDriver(server);
  });

  afterAll(async () => {
    driver?.close();
    await oracle?.end();
  });

  test("insert id above 2^53 is a string; no auto-increment gives null", async () => {
    const inserted = await driver.query("INSERT INTO conf_stmt (v) VALUES (?)", [1]);
    expect(inserted).toMatchObject({ affectedRows: 1, changedRows: 1, insertId: "1152921504606846976" });
    const text = await driver.query("INSERT INTO conf_stmt (v) VALUES (2)");
    expect(text.insertId).toBe("1152921504606846977");
    // A row of its own, removed after: the other tests expect the three rows of beforeAll.
    expect((await driver.query("INSERT INTO conf_plain VALUES (?, ?)", [4, 1])).insertId).toBeNull();
    await driver.query("DELETE FROM conf_plain WHERE id = 4");
  });

  test.each([
    ["text", "UPDATE conf_plain SET v = 1 WHERE id <= 3", []],
    ["binary", "UPDATE conf_plain SET v = ? WHERE id <= ?", [1, 3]],
  ] as const)("%s UPDATE: affectedRows counts found rows, changedRows the changed ones", async (_name, sql, params) => {
    const result = await driver.query(sql, [...params]);
    expect(result).toMatchObject({ affectedRows: 3, changedRows: 1 });
    await driver.query("UPDATE conf_plain SET v = 2 WHERE id = 3");
  });

  // MySQL only: MariaDB 10.4 and 11.4 refuse WITH before UPDATE (1064).
  test("WITH ... UPDATE: changedRows read from the info text as for UPDATE", async () => {
    if (server.flavor !== "mysql") return;
    const sql =
      "WITH c AS (SELECT 1 AS id UNION ALL SELECT 2 UNION ALL SELECT 3) UPDATE conf_plain JOIN c USING (id) SET v = ?";
    expect(await driver.query(sql, [1])).toMatchObject({ affectedRows: 3, changedRows: 1 });
    await driver.query("UPDATE conf_plain SET v = 2 WHERE id = 3");
  });

  test("DELETE: affected and changed rows are the deleted rows", async () => {
    await driver.query("INSERT INTO conf_plain VALUES (10, 0), (11, 0)");
    expect(await driver.query("DELETE FROM conf_plain WHERE id >= ?", [10])).toMatchObject({
      affectedRows: 2,
      changedRows: 2,
      insertId: null,
    });
  });

  test("ALTER TABLE then a cached SELECT * returns the new columns", async () => {
    const sql = "SELECT * FROM conf_plain WHERE id = ?";
    expect((await driver.query(sql, [1])).rows).toEqual([{ id: 1, v: 1 }]);
    await driver.query("ALTER TABLE conf_plain ADD COLUMN extra VARCHAR(10) DEFAULT 'new'");
    expect((await driver.query(sql, [1])).rows).toEqual([{ id: 1, v: 1, extra: "new" }]);
    await driver.query("ALTER TABLE conf_plain DROP COLUMN extra");
    expect((await driver.query(sql, [1])).rows).toEqual([{ id: 1, v: 1 }]);
  });

  test(`at most ${CACHE_SIZE} statements stay prepared per connection`, async () => {
    const own = await openDriver(server);
    const before = await preparedCount(oracle);
    for (let index = 0; index < CACHE_SIZE + 30; index += 1) {
      await own.query(`SELECT ? + ${index} AS n`, [1]);
    }
    const during = (await preparedCount(oracle)) - before;
    expect(during).toBeGreaterThan(0);
    expect(during).toBeLessThanOrEqual(CACHE_SIZE);
    expect((await own.query("SELECT ? + 1 AS n", [41])).rows).toEqual([{ n: 42 }]);
    own.close();
  });

  test("maxRows: RESULT_TOO_LARGE, then the connection still works", async () => {
    const limited = await openDriver(server, "maxRows=2");
    expect(await codeOf(limited.query("SELECT * FROM conf_plain"))).toBe("RESULT_TOO_LARGE");
    expect(await codeOf(limited.query("SELECT * FROM conf_plain WHERE id > ?", [0]))).toBe("RESULT_TOO_LARGE");
    expect((await limited.query("SELECT COUNT(*) AS n FROM conf_plain")).rows).toEqual([{ n: 3 }]);
    limited.close();
  });

  test("maxResultBytes: RESULT_TOO_LARGE on a few large rows", async () => {
    const limited = await openDriver(server, "maxResultBytes=1048576");
    const sql = "SELECT REPEAT('x', 400000) AS s FROM conf_plain";
    expect(await codeOf(limited.query(sql))).toBe("RESULT_TOO_LARGE");
    expect((await limited.query("SELECT 1 AS one")).rows).toEqual([{ one: 1 }]);
    limited.close();
  });
});
