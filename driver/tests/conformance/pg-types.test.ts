// driver/tests/conformance/pg-types.test.ts
// Values by type (plan §3.4) on PostgreSQL 14 and 17, local and TLS: limits (2^53 ± 1,
// NULL, 4-byte emoji, dates around the DST change, bytea 0x00–0xFF), compared with pg, plus
// the shapes the driver promises (booleans, strings for int8 beyond 2^53 and numeric).

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import type { PostgresConnection } from "../../src/postgres/connection";
import {
  assertPgServersUp,
  comparePg,
  openPgDriver,
  openPgOracle,
  PG_TARGETS,
  type PgOracle,
  pgSetup,
} from "./pg-support";

beforeAll(assertPgServersUp);

const ALL_BYTES = Buffer.from(Array.from({ length: 256 }, (_, index) => index));

describe.each(PG_TARGETS)("$name", ({ server, mode }) => {
  let driver: PostgresConnection;
  let oracle: PgOracle;
  const table = `conf_types_${mode}`;

  beforeAll(async () => {
    oracle = await openPgOracle(server);
    await pgSetup(
      oracle,
      `DROP TABLE IF EXISTS ${table}`,
      `CREATE TABLE ${table} (
        id int PRIMARY KEY, i2 smallint, i4 integer, i8 bigint, b boolean, f4 real, f8 double precision,
        n numeric(30, 6), t text, vc varchar(20), u uuid, j json, jb jsonb, d date, ts timestamp(3),
        tz timestamptz(3), tm time, iv interval, by bytea)`,
      `INSERT INTO ${table} VALUES
        (1, -32768, 2147483647, 9007199254740991, true, 1.1, 0.1, '12345678901234567890.123456', 'é€😀',
         'abc', 'a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11', '{"a": [1, 2]}', '{"b": null}', '2024-03-31',
         '2024-03-31 02:30:00.250', '2024-03-31 02:30:00.250+00', '13:45:00.5', '1 day 02:00:00', '\\x00ff80'),
        (2, 0, 0, 9007199254740992, false, -0.5, 1e300, '-0.000001', '', '', NULL, 'null', '[]',
         '2024-10-27', '2024-10-27 02:30:00', '2024-10-27 01:30:00+00', '00:00:00', '-1 mons', '\\x'),
        (3, NULL, NULL, -9223372036854775808, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
         NULL, NULL, NULL, NULL, NULL, NULL)`,
    );
    driver = await openPgDriver(server, mode);
  });

  afterAll(async () => {
    driver?.close();
    await oracle?.query(`DROP TABLE IF EXISTS ${table}`);
    await oracle?.end();
  });

  test("every column compares equal with pg", async () => {
    const { driver: ours, oracle: theirs } = await comparePg(driver, oracle, `SELECT * FROM ${table} ORDER BY id`);
    expect(ours).toEqual(theirs);
  });

  test("int8: a number up to 2^53 - 1, a string beyond", async () => {
    const { rows } = await driver.query(`SELECT i8 FROM ${table} ORDER BY id`);
    expect(rows).toEqual([{ i8: 9007199254740991 }, { i8: "9007199254740992" }, { i8: "-9223372036854775808" }]);
  });

  test("bool is a boolean, numeric and json are strings, NULL is an absent key", async () => {
    const { rows } = await driver.query(`SELECT b, n, j, i2 FROM ${table} ORDER BY id`);
    expect(rows).toEqual([
      { b: true, n: "12345678901234567890.123456", j: '{"a": [1, 2]}', i2: -32768 },
      { b: false, n: "-0.000001", j: "null", i2: 0 },
      {},
    ]);
  });

  test("bytea round trip of every byte value, bound in binary", async () => {
    const { rows } = await driver.query("SELECT ?::bytea AS v, length(?::bytea) AS n", [ALL_BYTES, ALL_BYTES]);
    expect(rows).toEqual([{ v: { __orvex_b64: ALL_BYTES.toString("base64") }, n: 256 }]);
  });

  test("4-byte emoji and text round trip through a parameter", async () => {
    const text = "é€😀\u0000-free";
    const value = text.replace("\u0000", "");
    expect((await driver.query("SELECT ?::text AS v", [value])).rows).toEqual([{ v: value }]);
  });

  test("2^53 + 1 sent as a string reaches int8 exactly", async () => {
    const { rows } = await driver.query("SELECT ?::int8 + 0 AS v", ["9007199254740993"]);
    expect(rows).toEqual([{ v: "9007199254740993" }]);
  });

  test("parameters of every JS type are inferred by the server", async () => {
    const { rows } = await driver.query(
      `SELECT count(*)::int AS n FROM ${table} WHERE id = ? AND b = ? AND f8 = ? AND t = ?`,
      [1, true, 0.1, "é€😀"],
    );
    expect(rows).toEqual([{ n: 1 }]);
  });
});
