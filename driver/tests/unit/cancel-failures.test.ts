// driver/tests/unit/cancel-failures.test.ts
// Failed server-side cancellations (S12) are counted and logged, at most once a minute.

import { describe, expect, test } from "bun:test";
import { CancelFailures } from "../../src/cancel-failures";

function recordingLogger(): { warnings: string[]; warn(message: string): void; error(message: string): void } {
  const warnings: string[] = [];
  return { warnings, warn: (message) => warnings.push(message), error: () => undefined };
}

describe("CancelFailures", () => {
  test("counts every failure and warns at most once per interval", () => {
    const logger = recordingLogger();
    let clock = 0;
    const failures = new CancelFailures(logger, () => clock, 60_000);
    failures.report("KILL QUERY refused: DB_ERROR (server error 1095)");
    failures.report("KILL QUERY refused: DB_ERROR (server error 1095)");
    expect(failures.count).toBe(2);
    expect(logger.warnings).toHaveLength(1);
    expect(logger.warnings[0]).toContain("server error 1095");
    expect(logger.warnings[0]).toContain("may still complete");
    clock = 60_000;
    failures.report("the KILL side connection could not open: CONNECT_FAILED");
    expect(logger.warnings).toHaveLength(2);
    expect(logger.warnings[1]).toContain("3 so far");
  });
});
