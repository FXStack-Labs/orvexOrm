// driver/tests/conformance/timezone.test.ts
// Node in Europe/Paris, server session time_zone '+00:00' (ADR 0007): DATETIME read as
// local time by default (as oxmysql), as UTC with timezone=utc; TIMESTAMP comes in the
// session time zone, so only timezone=utc (matching '+00:00') gives the true instant.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import type { MysqlConnection } from "../../src/mysql/connection";
import { assertServersUp, compareWithOracle, type Oracle, openDriver, openOracle, SERVERS, setup } from "./support";

beforeAll(assertServersUp);

describe.each(SERVERS)("$service", (server) => {
  let local: MysqlConnection;
  let utc: MysqlConnection;
  let oracle: Oracle;

  beforeAll(async () => {
    oracle = await openOracle(server);
    await setup(
      oracle,
      "SET time_zone = '+00:00'",
      "DROP TABLE IF EXISTS conf_tz",
      "CREATE TABLE conf_tz (id INT PRIMARY KEY, dt DATETIME(3), ts TIMESTAMP(3) NULL, d DATE)",
      `INSERT INTO conf_tz VALUES
        (1, '2024-07-01 12:00:00.250', '2024-07-01 12:00:00.250', '2024-07-01'),
        (2, '2024-03-31 02:30:00', '2024-03-31 02:30:00', '2024-03-31'),
        (3, '2024-10-27 02:30:00', '2024-10-27 02:30:00', '2024-10-27')`,
    );
    local = await openDriver(server);
    utc = await openDriver(server, "timezone=utc");
    // timezone=utc sets the session time_zone itself (A-14); local keeps the server's.
    await local.query("SET time_zone = '+00:00'");
  });

  afterAll(async () => {
    local?.close();
    utc?.close();
    await oracle?.end();
  });

  test("Node really runs in Paris for this suite", () => {
    expect(new Date(2024, 6, 1).getTimezoneOffset()).toBe(-120);
  });

  test.each([
    ["text", "SELECT * FROM conf_tz ORDER BY id", []],
    ["binary", "SELECT * FROM conf_tz WHERE id > ? ORDER BY id", [0]],
  ] as const)("%s, timezone=local: Paris wall clock, same as mysql2", async (_name, sql, params) => {
    const { rows } = await local.query(sql, [...params]);
    expect(rows[0]).toEqual({
      id: 1,
      dt: new Date(2024, 6, 1, 12, 0, 0, 250).getTime(),
      ts: new Date(2024, 6, 1, 12, 0, 0, 250).getTime(),
      d: new Date(2024, 6, 1).getTime(),
    });
    expect(rows[1]?.dt).toBe(new Date(2024, 2, 31, 2, 30).getTime());
    expect(rows[2]?.dt).toBe(new Date(2024, 9, 27, 2, 30).getTime());
    const compared = await compareWithOracle(local, oracle, sql, [...params]);
    expect(compared.driver).toEqual(compared.oracle);
  });

  test.each([
    ["text", "SELECT * FROM conf_tz WHERE id = 1", []],
    ["binary", "SELECT * FROM conf_tz WHERE id = ?", [1]],
  ] as const)("%s, timezone=utc: the true instant of TIMESTAMP", async (_name, sql, params) => {
    const { rows } = await utc.query(sql, [...params]);
    expect(rows[0]).toEqual({
      id: 1,
      dt: Date.UTC(2024, 6, 1, 12, 0, 0, 250),
      ts: Date.UTC(2024, 6, 1, 12, 0, 0, 250),
      d: Date.UTC(2024, 6, 1),
    });
    const [instant] = (await utc.query("SELECT UNIX_TIMESTAMP(ts) * 1000 AS ms FROM conf_tz WHERE id = 1")).rows;
    expect(Number(instant?.ms)).toBe(rows[0]?.ts as number);
  });
});
