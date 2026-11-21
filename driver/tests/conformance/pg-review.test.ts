// driver/tests/conformance/pg-review.test.ts
// Cases from the J5 review, on PostgreSQL 14 and 17: a query that fails mid-answer never
// leaves its tail to the next one, DateStyle or TimeZone changed by a function closes the
// connection, 40000 params run, dates beyond the JavaScript range stay text, and the
// parameter encodings left to the dialect (booleans, large numbers) are pinned.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import type { PostgresConnection } from "../../src/postgres/connection";
import { PG_SERVERS } from "../integration/pg-servers";
import { assertPgServersUp, codeOf, openPgDriver, openPgOracle, type PgOracle, pgSetup } from "./pg-support";

beforeAll(assertPgServersUp);

const BULK_PARAMS = 40_000;

describe.each(PG_SERVERS)("$service", (server) => {
  let oracle: PgOracle;

  beforeAll(async () => {
    oracle = await openPgOracle(server);
    await pgSetup(
      oracle,
      `CREATE OR REPLACE FUNCTION conf_german_date() RETURNS date LANGUAGE plpgsql AS $$
       BEGIN PERFORM set_config('DateStyle', 'German', false); RETURN DATE '2020-01-02'; END $$`,
      `CREATE OR REPLACE FUNCTION conf_new_zone() RETURNS int LANGUAGE plpgsql AS $$
       BEGIN PERFORM set_config('TimeZone', 'America/New_York', false); RETURN 1; END $$`,
    );
  });

  afterAll(async () => {
    await oracle?.query("DROP FUNCTION IF EXISTS conf_german_date(), conf_new_zone()");
    await oracle?.end();
  });

  async function withDriver(run: (driver: PostgresConnection) => Promise<void>): Promise<void> {
    const driver = await openPgDriver(server);
    try {
      await run(driver);
    } finally {
      driver.close();
    }
  }

  test("set_config('DateStyle') then a date: refused, the connection closes (no desync)", () =>
    withDriver(async (driver) => {
      expect(await codeOf(driver.query("SELECT set_config('DateStyle', 'German', false)"))).toBe(
        "STATEMENT_UNSUPPORTED",
      );
      expect(driver.isOpen).toBe(false);
      expect(await codeOf(driver.query("SELECT '2020-01-02'::date AS d"))).toBe("CONNECTION_LOST");
    }));

  test("a function that changes DateStyle in its body: STATEMENT_UNSUPPORTED, connection closed", () =>
    withDriver(async (driver) => {
      expect(await codeOf(driver.query("SELECT conf_german_date() AS d"))).toBe("STATEMENT_UNSUPPORTED");
      expect(driver.isOpen).toBe(false);
    }));

  test("a function that changes TimeZone: STATEMENT_UNSUPPORTED, connection closed", () =>
    withDriver(async (driver) => {
      expect(await codeOf(driver.query("SELECT conf_new_zone() AS n"))).toBe("STATEMENT_UNSUPPORTED");
      expect(driver.isOpen).toBe(false);
    }));

  test(`${BULK_PARAMS} params in one statement run`, () =>
    withDriver(async (driver) => {
      const params = Array.from({ length: BULK_PARAMS }, (_, index) => index);
      const sql = `SELECT (ARRAY[${params.map(() => "?::int").join(",")}])[${BULK_PARAMS}] AS last`;
      const { rows } = await driver.query(sql, params);
      expect(rows).toEqual([{ last: BULK_PARAMS - 1 }]);
    }));

  test("dates beyond the JavaScript range come back as the server text", () =>
    withDriver(async (driver) => {
      const { rows } = await driver.query(
        "SELECT '294277-01-01'::date AS d, '294276-12-31 23:59:59'::timestamp AS ts, " +
          "'294276-12-31 23:59:59+00'::timestamptz AS tz",
      );
      expect(rows).toEqual([
        {
          d: "294277-01-01",
          ts: "294276-12-31 23:59:59",
          tz: expect.stringMatching(/^29427[67]-/),
        },
      ]);
      expect(driver.isOpen).toBe(true);
    }));

  test("pinned for J7: a boolean bound to an int is INVALID_VALUE; large and tiny numbers bind", () =>
    withDriver(async (driver) => {
      expect(await codeOf(driver.query("SELECT ?::int AS v", [true]))).toBe("INVALID_VALUE");
      const { rows } = await driver.query("SELECT ?::float8 AS big, ?::float8 AS tiny, ?::numeric AS n, ?::int8 AS i", [
        1e21,
        1e-7,
        1e21,
        2 ** 53 - 1,
      ]);
      expect(rows).toEqual([{ big: 1e21, tiny: 1e-7, n: "1000000000000000000000", i: 2 ** 53 - 1 }]);
    }));
});
