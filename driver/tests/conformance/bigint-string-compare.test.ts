// driver/tests/conformance/bigint-string-compare.test.ts
// ARGUS A-03: a Lua integer outside ±2^53 (a Steam64 or Discord id) reaches the driver as a
// decimal string, bound as VAR_STRING. Compared with a BIGINT column, MySQL and MariaDB may
// convert both sides to DOUBLE, which cannot tell 76561198000000000 from …001. Two
// neighbouring ids, with and without an index, in SELECT, UPDATE and DELETE: the statement
// must touch exactly the row named. Result (2.0.0-rc.1): not reproduced on MySQL 8.0, 8.4,
// MariaDB 10.4 and 11.4 (prepared statements carry the comparison as an exact integer);
// kept as a guard.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import type { MysqlConnection } from "../../src/mysql/connection";
import { assertServersUp, type Oracle, openDriver, openOracle, SERVERS, setup } from "./support";

beforeAll(assertServersUp);

/** Two ids 1 apart, both above 2^53: equal once converted to DOUBLE. */
const LOW = "76561198000000000";
const HIGH = "76561198000000001";

const TABLES = [
  ["no index", "conf_big_plain", "CREATE TABLE conf_big_plain (sid BIGINT NOT NULL, v INT NOT NULL)"],
  ["primary key", "conf_big_pk", "CREATE TABLE conf_big_pk (sid BIGINT NOT NULL PRIMARY KEY, v INT NOT NULL)"],
  [
    "unsigned, indexed",
    "conf_big_idx",
    "CREATE TABLE conf_big_idx (sid BIGINT UNSIGNED NOT NULL, v INT NOT NULL, KEY (sid))",
  ],
] as const;

describe.each(SERVERS)("$service", (server) => {
  let driver: MysqlConnection;
  let oracle: Oracle;

  beforeAll(async () => {
    oracle = await openOracle(server);
    driver = await openDriver(server);
  });

  afterAll(async () => {
    driver?.close();
    if (oracle !== undefined) {
      for (const [, table] of TABLES) await oracle.query(`DROP TABLE IF EXISTS ${table}`);
      await oracle.end();
    }
  });

  describe.each(TABLES)("%s", (_label, table, create) => {
    beforeAll(async () => {
      await setup(oracle, `DROP TABLE IF EXISTS ${table}`, create);
    });

    async function reset(): Promise<void> {
      await setup(oracle, `DELETE FROM ${table}`, `INSERT INTO ${table} VALUES (${LOW}, 0), (${HIGH}, 0)`);
    }

    test("SELECT … WHERE sid = ? returns only the row named", async () => {
      await reset();
      const result = await driver.query(`SELECT sid FROM ${table} WHERE sid = ?`, [HIGH]);
      expect(result.rows).toEqual([{ sid: HIGH }]);
    });

    test("SELECT … WHERE sid IN (?, ?) with a neighbour absent returns only the row named", async () => {
      await reset();
      const result = await driver.query(`SELECT sid FROM ${table} WHERE sid IN (?, ?)`, [HIGH, "76561198000000002"]);
      expect(result.rows).toEqual([{ sid: HIGH }]);
    });

    test("UPDATE … WHERE sid = ? changes only the row named", async () => {
      await reset();
      const result = await driver.query(`UPDATE ${table} SET v = 1 WHERE sid = ?`, [HIGH]);
      expect(result.affectedRows).toBe(1);
      const [rows] = await oracle.query(`SELECT CAST(sid AS CHAR) AS sid FROM ${table} WHERE v = 1`);
      expect(rows as unknown).toEqual([{ sid: HIGH }]);
    });

    test("DELETE … WHERE sid = ? removes only the row named", async () => {
      await reset();
      const result = await driver.query(`DELETE FROM ${table} WHERE sid = ?`, [LOW]);
      expect(result.affectedRows).toBe(1);
      const [rows] = await oracle.query(`SELECT CAST(sid AS CHAR) AS sid FROM ${table}`);
      expect(rows as unknown).toEqual([{ sid: HIGH }]);
    });
  });
});
