// driver/tests/conformance/timeouts.test.ts
// SELECT SLEEP(5) with a 500 ms limit: QUERY_TIMEOUT on time, the query killed on the
// server (no longer in the process list) through a reused side connection, and the
// original connection usable again (plan J3). Durations use performance.now(): the wall
// clock can step back (WSL2 resyncs it by ~0.9 s every ~32 s), which made these flaky.

import { afterAll, afterEach, beforeAll, describe, expect, test } from "bun:test";
import type { MysqlConnection } from "../../src/mysql/connection";
import { KillSwitch } from "../../src/mysql/kill-switch";
import { assertServersUp, codeOf, type Oracle, openDriver, openOracle, SERVERS } from "./support";

const TIMEOUT_MS = 500;
// Bun's timers can fire a few ms early on a loaded machine (491 ms seen for 500 ms).
const EARLY_FIRE_MS = 20;
// The QUERY_TIMEOUT contract the other way: it fires on time, at most this late on a loaded runner.
const LATE_FIRE_MS = 400;
// Killed on the server, the query ends far before its SLEEP(5): past this, it ran to its end.
const KILLED_WITHIN_MS = 3000;

beforeAll(assertServersUp);

async function runningSleeps(oracle: Oracle, connectionId: number): Promise<number> {
  const [rows] = await oracle.execute(
    "SELECT COUNT(*) AS n FROM information_schema.PROCESSLIST WHERE ID = ? AND INFO LIKE '%SLEEP%'",
    [connectionId],
  );
  return Number((rows as Array<{ n: number }>)[0]?.n);
}

describe.each(SERVERS)("$service", (server) => {
  let driver: MysqlConnection;
  let oracle: Oracle;
  let opened = 0;
  const kill = new KillSwitch(() => {
    opened += 1;
    return openDriver(server);
  });

  beforeAll(async () => {
    oracle = await openOracle(server);
    driver = await openDriver(server);
  });

  afterEach(async () => {
    await driver?.idle();
  });

  afterAll(async () => {
    kill.close();
    driver?.close();
    await oracle?.end();
  });

  test.each([
    ["text", "SELECT SLEEP(5) AS slept", []],
    ["prepared", "SELECT SLEEP(?) AS slept", [5]],
  ] as const)("%s: killed on the server, connection reused", async (_name, sql, params) => {
    const started = performance.now();
    const code = await codeOf(driver.query(sql, [...params], { timeoutMs: TIMEOUT_MS, canceller: kill }));
    const elapsed = performance.now() - started;
    expect(code).toBe("QUERY_TIMEOUT");
    expect(elapsed).toBeGreaterThanOrEqual(TIMEOUT_MS - EARLY_FIRE_MS);
    expect(elapsed).toBeLessThan(TIMEOUT_MS + LATE_FIRE_MS);
    expect(await driver.idle()).toBe(true);
    expect(performance.now() - started).toBeLessThan(KILLED_WITHIN_MS);
    expect(await runningSleeps(oracle, driver.connectionId)).toBe(0);
    expect((await driver.query("SELECT ? AS v", [7])).rows).toEqual([{ v: 7 }]);
  });

  test("the side connection is opened once and reused", () => {
    expect(opened).toBe(1);
  });

  // Closing the socket alone does not stop the query on the server (SLEEP keeps running
  // after the disconnect): that is why the pool always gives a canceller.
  test("a timeout without canceller closes the connection", async () => {
    const lone = await openDriver(server);
    expect(await codeOf(lone.query("SELECT SLEEP(1)", [], { timeoutMs: 200 }))).toBe("QUERY_TIMEOUT");
    expect(await lone.idle()).toBe(false);
    expect(lone.state).toBe("closed");
  });
});
