// driver/tests/unit/random.test.ts

import { describe, expect, test } from "bun:test";
import { secureRandomHex } from "../../src/fivem/random";
import { DriverError } from "../../src/protocol/envelope";

describe("secureRandomHex", () => {
  test("returns count bytes as lowercase hex", () => {
    expect(secureRandomHex(16)).toMatch(/^[0-9a-f]{32}$/);
    expect(secureRandomHex(1)).toMatch(/^[0-9a-f]{2}$/);
  });

  test("successive calls differ (cryptographically random, not constant)", () => {
    expect(secureRandomHex(32)).not.toEqual(secureRandomHex(32));
  });

  test("rejects a non-positive, non-integer, or too-large count", () => {
    expect(() => secureRandomHex(0)).toThrow();
    expect(() => secureRandomHex(-1)).toThrow();
    expect(() => secureRandomHex(1.5)).toThrow();
    expect(() => secureRandomHex(4097)).toThrow();
  });

  test("the refusal is PARAMS_INVALID and names no value", () => {
    let caught: unknown = null;
    try {
      secureRandomHex(123457);
    } catch (error) {
      caught = error;
    }
    expect(caught).toBeInstanceOf(DriverError);
    expect((caught as DriverError).code).toBe("PARAMS_INVALID");
    expect((caught as DriverError).message).not.toContain("123457");
  });

  test("rejects a non-number count (untrusted bridge input)", () => {
    expect(() => secureRandomHex("16")).toThrow();
    expect(() => secureRandomHex(undefined)).toThrow();
    expect(() => secureRandomHex(null)).toThrow();
  });
});
