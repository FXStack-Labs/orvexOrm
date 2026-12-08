// driver/tests/conformance/pg-timeouts.test.ts
// pg_sleep(5) with a 500 ms limit on PostgreSQL 14 and 17, local and TLS: QUERY_TIMEOUT on
// time, the query canceled on the server (CancelRequest, through TLS when the connection
// uses it), the connection usable again; and the server-side statement_timeout.
// Durations use performance.now(): the wall clock can step back (WSL2 resyncs it by
// ~0.9 s every ~32 s), which made these tests flaky. After each test the connection is
// waited idle, so one failure does not cascade into "already running a command".

import { afterAll, afterEach, beforeAll, describe, expect, test } from "bun:test";
import type { PostgresConnection } from "../../src/postgres/connection";
import { assertPgServersUp, codeOf, openPgDriver, openPgOracle, PG_TARGETS, type PgOracle } from "./pg-support";

const TIMEOUT_MS = 500;
// Bun's timers can fire a few ms early on a loaded machine (491 ms seen for 500 ms).
const EARLY_FIRE_MS = 20;
// The QUERY_TIMEOUT contract the other way: it fires on time, at most this late on a loaded runner.
const LATE_FIRE_MS = 400;
// Canceled on the server, the query ends far before its pg_sleep(5): past this, it ran to its end.
const CANCELED_WITHIN_MS = 3000;

beforeAll(assertPgServersUp);

async function runningSleeps(oracle: PgOracle, pid: number): Promise<number> {
  const { rows } = await oracle.query(
    "SELECT count(*)::int AS n FROM pg_stat_activity WHERE pid = $1 AND state = 'active' AND query LIKE '%pg_sleep%'",
    [pid],
  );
  return Number(rows[0]?.n);
}

describe.each(PG_TARGETS)("$name", ({ server, mode }) => {
  let driver: PostgresConnection;
  let oracle: PgOracle;

  beforeAll(async () => {
    oracle = await openPgOracle(server);
    driver = await openPgDriver(server, mode);
  });

  afterEach(async () => {
    await driver?.idle();
  });

  afterAll(async () => {
    driver?.close();
    await oracle?.end();
  });

  test.each([
    ["without params", "SELECT pg_sleep(5) AS slept", []],
    ["with params", "SELECT pg_sleep(?) AS slept", [5]],
  ] as const)("%s: canceled on the server, connection reused", async (_name, sql, params) => {
    const started = performance.now();
    const code = await codeOf(driver.query(sql, [...params], { timeoutMs: TIMEOUT_MS }));
    const elapsed = performance.now() - started;
    expect(code).toBe("QUERY_TIMEOUT");
    expect(elapsed).toBeGreaterThanOrEqual(TIMEOUT_MS - EARLY_FIRE_MS);
    expect(elapsed).toBeLessThan(TIMEOUT_MS + LATE_FIRE_MS);
    expect(await driver.idle()).toBe(true);
    expect(performance.now() - started).toBeLessThan(CANCELED_WITHIN_MS);
    expect(await runningSleeps(oracle, driver.processId)).toBe(0);
    expect((await driver.query("SELECT ?::int AS v", [7])).rows).toEqual([{ v: 7 }]);
  });

  test("the server-side statement_timeout ends a query on its own (QUERY_TIMEOUT)", async () => {
    await driver.query("SET statement_timeout = 200");
    try {
      expect(await codeOf(driver.query("SELECT pg_sleep(2)"))).toBe("QUERY_TIMEOUT");
    } finally {
      await driver.query("RESET statement_timeout");
    }
  });
});
