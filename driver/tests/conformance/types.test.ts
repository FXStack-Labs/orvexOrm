// driver/tests/conformance/types.test.ts
// Decoded values on every server, text and binary protocols, against mysql2 and against the
// promises of plan §3.4: limits around 2^53 and 2^64, NULL, 4-byte emoji, dates on the
// Paris clock changes, BLOB 0x00..0xFF, TINYINT(1) and BIT(1) as booleans.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import type { MysqlConnection } from "../../src/mysql/connection";
import { assertServersUp, compareWithOracle, type Oracle, openDriver, openOracle, SERVERS, setup } from "./support";

const ALL_BYTES = Buffer.from(Array.from({ length: 256 }, (_, index) => index));
const JSON_TEXT = '{"a": [1, 2, {"b": null}], "emoji": "😀"}';

const CREATE = `CREATE TABLE conf_types (
  id INT PRIMARY KEY,
  t TINYINT, tu TINYINT UNSIGNED, flag TINYINT(1), s SMALLINT, m MEDIUMINT, i INT, iu INT UNSIGNED,
  b BIGINT, bu BIGINT UNSIGNED, f FLOAT, d DOUBLE, dec1 DECIMAL(30,10), y YEAR,
  dt DATETIME, dt6 DATETIME(6), dd DATE, tm TIME, tm3 TIME(3),
  vc VARCHAR(100), ch CHAR(5), tx TEXT, en ENUM('a','b'), st SET('x','y'),
  bl BLOB, vb VARBINARY(300), bt BIT(1), b9 BIT(9), js JSON
) CHARACTER SET utf8mb4`;

const ROWS = [
  `(1, -128, 255, 0, -32768, -8388608, -2147483648, 4294967295,
    9007199254740991, 18446744073709551615, 1.1, 0.1, '-12345678901234567890.0123456789', 2024,
    '2024-03-31 02:30:00', '2024-10-27 02:30:00.123456', '1970-01-01', '-838:59:59', '12:34:56.789',
    'héllo 😀 emoji', 'ab', REPEAT('x', 60000), 'b', 'x,y',
    UNHEX('${ALL_BYTES.toString("hex")}'), UNHEX('00FF80'), b'1', b'100000010', '${JSON_TEXT}')`,
  `(2, 127, 0, 1, 32767, 8388607, 2147483647, 0,
    9007199254740993, 9223372036854775808, 123456.7, -1.7976931348623157e308, '0.0000000001', 1901,
    '2024-07-01 12:00:00', '1000-01-01 00:00:00.000001', '9999-12-31', '00:00:00', '-00:00:01.500',
    '', 'abcde', '', 'a', '', UNHEX(''), UNHEX(''), b'0', b'0', '[]')`,
  "(3, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL)",
  `(4, 0, 0, 5, 0, 0, 0, 0, -9223372036854775808, 0, 0, 0, 0, 2000,
    '0000-00-00 00:00:00', '2024-01-01 00:00:00', '0000-00-00', '838:59:59', '00:00:00',
    'x', 'x', 'x', 'a', 'x', UNHEX('00'), UNHEX('00'), b'0', b'1', '1')`,
];

const SELECT_TEXT = "SELECT * FROM conf_types ORDER BY id";
const SELECT_BINARY = "SELECT * FROM conf_types WHERE id >= ? ORDER BY id";
/** mysql2 turns a zero date into a date of 1899; the driver answers NULL (checked below). */
const ORACLE_SQL_TEXT = "SELECT * FROM conf_types WHERE id <> 4 ORDER BY id";
const ORACLE_SQL_BINARY = "SELECT * FROM conf_types WHERE id >= ? AND id <> 4 ORDER BY id";

beforeAll(assertServersUp);

describe.each(SERVERS)("$service", (server) => {
  let driver: MysqlConnection;
  let oracle: Oracle;

  beforeAll(async () => {
    oracle = await openOracle(server);
    await setup(oracle, "SET SESSION sql_mode = ''", "DROP TABLE IF EXISTS conf_types", CREATE);
    await setup(oracle, `INSERT INTO conf_types VALUES ${ROWS.join(",")}`);
    driver = await openDriver(server);
  });

  afterAll(async () => {
    driver?.close();
    await oracle?.end();
  });

  test("text protocol: same values as mysql2", async () => {
    const { driver: ours, oracle: theirs } = await compareWithOracle(driver, oracle, ORACLE_SQL_TEXT);
    expect(ours).toEqual(theirs);
  });

  test("binary protocol: same values as mysql2", async () => {
    const { driver: ours, oracle: theirs } = await compareWithOracle(driver, oracle, ORACLE_SQL_BINARY, [0]);
    expect(ours).toEqual(theirs);
  });

  test("both protocols agree (FLOAT aside: the text protocol rounds it to 6 digits)", async () => {
    const text = (await driver.query(SELECT_TEXT)).rows.map(({ f: _f, ...rest }) => rest);
    const binary = (await driver.query(SELECT_BINARY, [0])).rows.map(({ f: _f, ...rest }) => rest);
    expect(binary).toEqual(text);
  });

  test.each([
    ["text", SELECT_TEXT, []],
    ["binary", SELECT_BINARY, [0]],
  ] as const)("%s protocol: plan §3.4 values", async (_name, sql, params) => {
    const [first, second, third, fourth] = (await driver.query(sql, [...params])).rows;
    expect(first).toMatchObject({
      t: -128,
      tu: 255,
      flag: false,
      iu: 4294967295,
      b: 9007199254740991,
      bu: "18446744073709551615",
      d: 0.1,
      dec1: "-12345678901234567890.0123456789",
      dt: new Date(2024, 2, 31, 2, 30).getTime(),
      dt6: new Date(2024, 9, 27, 2, 30, 0, 123).getTime(),
      dd: new Date(1970, 0, 1).getTime(),
      tm: "-838:59:59",
      tm3: "12:34:56.789",
      vc: "héllo 😀 emoji",
      bl: { __orvex_b64: ALL_BYTES.toString("base64") },
      vb: { __orvex_b64: Buffer.from([0, 255, 128]).toString("base64") },
      bt: true,
      b9: 258,
      st: "x,y",
    });
    expect(JSON.parse(first?.js as string)).toEqual(JSON.parse(JSON_TEXT));
    expect(second).toMatchObject({ flag: true, b: "9007199254740993", bu: "9223372036854775808", bt: false });
    expect(third).toEqual({ id: 3 });
    expect(fourth).toMatchObject({ flag: true, b: "-9223372036854775808", tm: "838:59:59" });
    expect(fourth?.dt).toBeUndefined();
    expect(fourth?.dd).toBeUndefined();
  });

  test("binds of every type round-trip through a prepared INSERT", async () => {
    await setup(oracle, "DROP TABLE IF EXISTS conf_binds");
    await setup(
      oracle,
      "CREATE TABLE conf_binds (id INT PRIMARY KEY, i BIGINT, bu BIGINT UNSIGNED, d DOUBLE, ok TINYINT(1), s VARCHAR(50), bl BLOB, n INT) CHARACTER SET utf8mb4",
    );
    const insert = "INSERT INTO conf_binds VALUES (?, ?, ?, ?, ?, ?, ?, ?)";
    await driver.query(insert, [1, -(2 ** 53) + 1, 2n ** 64n - 1n, 2.5, true, "😀 ok", ALL_BYTES, null]);
    await driver.query(insert, [2, "9007199254740993", 0, -0, false, "", Buffer.alloc(0), 7]);
    const { rows } = await driver.query("SELECT * FROM conf_binds ORDER BY id");
    expect(rows).toEqual([
      {
        id: 1,
        i: -(2 ** 53) + 1,
        bu: "18446744073709551615",
        d: 2.5,
        ok: true,
        s: "😀 ok",
        bl: { __orvex_b64: ALL_BYTES.toString("base64") },
      },
      { id: 2, i: "9007199254740993", bu: 0, d: 0, ok: false, s: "", bl: { __orvex_b64: "" }, n: 7 },
    ]);
  });

  test("NaN as a bind: PARAMS_INVALID before anything is sent", async () => {
    await expect(driver.query("SELECT ?", [Number.NaN])).rejects.toMatchObject({ code: "PARAMS_INVALID" });
    expect((await driver.query("SELECT 1 AS one")).rows).toEqual([{ one: 1 }]);
  });

  test("if row.flag: 0 reads as false, so the Lua test is false", async () => {
    const { rows } = await driver.query("SELECT flag FROM conf_types WHERE id = ?", [1]);
    expect(rows[0]?.flag).toBe(false);
  });
});
