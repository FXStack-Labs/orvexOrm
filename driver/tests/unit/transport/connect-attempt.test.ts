// driver/tests/unit/transport/connect-attempt.test.ts
// An exception that is not a DriverError while a connection opens (a bug) becomes
// INTERNAL_ERROR, whose message never repeats the exception text; the original is kept as its
// cause for the console line of the bridge.

import { describe, expect, test } from "bun:test";
import { DriverError } from "../../../src/protocol/envelope";
import { attemptConnection } from "../../../src/transport/connect-attempt";

const TIMEOUT_MS = 10_000;

describe("attemptConnection: an unexpected exception", () => {
  test("is INTERNAL_ERROR with the original as cause", async () => {
    const original = new TypeError("secret-value");
    let caught: unknown;
    try {
      await attemptConnection<{ destroy(): void }>(() => Promise.reject(original), TIMEOUT_MS);
    } catch (error) {
      caught = error;
    }
    expect(caught).toBeInstanceOf(DriverError);
    expect(caught).toMatchObject({ code: "INTERNAL_ERROR" });
    expect(String((caught as Error).message)).not.toContain("secret-value");
    expect((caught as Error).cause).toBe(original);
  });
});
