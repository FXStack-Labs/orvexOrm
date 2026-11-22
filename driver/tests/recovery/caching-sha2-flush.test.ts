// driver/tests/recovery/caching-sha2-flush.test.ts
// caching_sha2_password over unverified remote TLS (sslmode=require) after FLUSH PRIVILEGES
// (ARGUS A-07): the server cache is empty, so the driver refuses the full authentication
// (AUTH_UNSUPPORTED, ADR 0003). That refusal depends on the server state: once another
// client has logged in and refilled the cache, the same driver must recover within the
// transient backoff (30 s at most), not after the 5-minute delay of a permanent failure.
// Runs against the MySQL 8.4 container of tests/docker/compose.yml:
//   bun run test:recovery

import { afterEach, describe, expect, test } from "bun:test";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import type { Logger } from "../../src/fivem/log";
import { DriverError } from "../../src/protocol/envelope";
import { CA, connectAndPing, DOCKER_DIR, flushPrivileges, MYSQL84, remoteUrl, SHA2 } from "../integration/servers";

/** Transient backoff cap (30 s) plus the time of the attempts themselves. */
const RECOVERY_BOUND_MS = 35_000;
const RECOVERY_DEADLINE_MS = 60_000;
/** Failures that open the breaker (its threshold). */
const OPENING_FAILURES = 3;

let driver: Driver | undefined;

afterEach(() => {
  driver?.shutdown();
  driver = undefined;
});

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function attempt(subject: Driver): Promise<string> {
  try {
    await subject.query("recovery", "SELECT 1 AS v", [], 0, { timeoutMs: 5000 });
    return "OK";
  } catch (error) {
    return error instanceof DriverError ? error.code : `UNTYPED ${String(error)}`;
  }
}

async function untilSuccess(subject: Driver): Promise<number> {
  const startedAt = performance.now();
  while (performance.now() - startedAt < RECOVERY_DEADLINE_MS) {
    if ((await attempt(subject)) === "OK") return performance.now() - startedAt;
    await sleep(250);
  }
  throw new Error(`no successful query ${RECOVERY_DEADLINE_MS} ms after the cache was refilled`);
}

describe("MySQL 8.4, caching_sha2_password, sslmode=require, FLUSH PRIVILEGES", () => {
  test("the driver recovers within the transient backoff once the cache is refilled", async () => {
    const lines: string[] = [];
    const logger: Logger = { warn: (line) => lines.push(line), error: (line) => lines.push(line) };
    const url = remoteUrl(MYSQL84, SHA2, "sslmode=require&poolSize=1&connectTimeout=2000&acquireTimeout=3000");
    const values: Record<string, string> = { orvex_connection_string: url, orvex_boot_wait_ms: "0" };

    flushPrivileges(MYSQL84.service);
    driver = new Driver(
      loadDriverConfig((name) => values[name] ?? ""),
      { logger, resourceDir: DOCKER_DIR },
    );
    driver.start();

    const codes: string[] = [];
    while (codes.length < OPENING_FAILURES + 2) {
      codes.push(await attempt(driver));
      await sleep(100);
    }
    expect(codes[0]).toBe("AUTH_UNSUPPORTED");
    expect(codes).not.toContain("OK");

    // Another client logs in with full authentication: the server cache is filled again.
    await connectAndPing(remoteUrl(MYSQL84, SHA2, `sslmode=verify-ca&${CA}`));
    const recoveredAfterMs = await untilSuccess(driver);

    expect(recoveredAfterMs).toBeLessThan(RECOVERY_BOUND_MS);
    expect(lines.join("\n")).not.toContain(SHA2.password);
    process.stderr.write(`caching_sha2 recovery after the cache refill: ${Math.round(recoveredAfterMs)} ms\n`);
  }, 120_000);
});
