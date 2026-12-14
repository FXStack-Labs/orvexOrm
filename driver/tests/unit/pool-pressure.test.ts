// driver/tests/unit/pool-pressure.test.ts
// Calls refused for want of a connection (POOL_TIMEOUT, POOL_BUSY) are logged, at most once a
// minute, with how many were refused since the last line: a sustained wait is visible in the
// console, not only in stats().

import { describe, expect, test } from "bun:test";
import { PoolPressure } from "../../src/pool-pressure";

function recordingLogger(): { warnings: string[]; warn(message: string): void; error(message: string): void } {
  const warnings: string[] = [];
  return { warnings, warn: (message) => warnings.push(message), error: () => undefined };
}

describe("PoolPressure", () => {
  test("warns on the first refusal, then at most once per interval with the count since", () => {
    const logger = recordingLogger();
    let clock = 0;
    const pressure = new PoolPressure(logger, 10, () => clock, 60_000);
    pressure.report("POOL_TIMEOUT");
    expect(logger.warnings).toHaveLength(1);
    expect(logger.warnings[0]).toContain("POOL_TIMEOUT 1");
    expect(logger.warnings[0]).toContain("poolSize 10");
    clock = 30_000;
    pressure.report("POOL_TIMEOUT");
    pressure.report("POOL_BUSY");
    expect(logger.warnings).toHaveLength(1);
    clock = 60_000;
    pressure.report("POOL_BUSY");
    expect(logger.warnings).toHaveLength(2);
    expect(logger.warnings[1]).toContain("POOL_TIMEOUT 1, POOL_BUSY 2");
  });

  test("ignores every other error code", () => {
    const logger = recordingLogger();
    const pressure = new PoolPressure(logger, 10, () => 0, 60_000);
    pressure.report("DB_ERROR");
    pressure.report("QUERY_TIMEOUT");
    expect(logger.warnings).toHaveLength(0);
  });
});
