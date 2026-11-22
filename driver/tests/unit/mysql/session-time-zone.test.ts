// driver/tests/unit/mysql/session-time-zone.test.ts
// The session time_zone a MySQL / MariaDB connection sets at opening (ADR 0007, A-14).

import { describe, expect, test } from "bun:test";
import type { Timezone } from "../../../src/config/option-values";
import { refusedTimeZone, sessionTimeZone } from "../../../src/mysql/connection";
import { isPermanentFailure } from "../../../src/pool/breaker";
import { DriverError } from "../../../src/protocol/envelope";

describe("sessionTimeZone", () => {
  test("local keeps the server's time_zone", () => {
    expect(sessionTimeZone("local")).toBeNull();
  });

  test("utc is +00:00, an offset is itself", () => {
    expect(sessionTimeZone("utc")).toBe("+00:00");
    expect(sessionTimeZone("+02:00")).toBe("+02:00");
    expect(sessionTimeZone("-05:30")).toBe("-05:30");
  });

  test("anything else is refused before it reaches SQL", () => {
    expect(() => sessionTimeZone("+02:00'; DROP TABLE t; --" as Timezone)).toThrow(
      expect.objectContaining({ code: "CONFIG_INVALID" }),
    );
  });
});

describe("refusedTimeZone (G2 review of A-14)", () => {
  const serverError = new DriverError("DB_ERROR", "unknown time zone", { dbCode: 1298, sqlState: "HY000" });

  test.each([
    ["mariadb", "-12:59..+13:00"],
    ["mysql", "-13:59..+14:00"],
  ] as const)("%s: CONFIG_INVALID naming the option and the accepted range, never the server text", (flavor, range) => {
    const error = refusedTimeZone(serverError, flavor);
    expect(error.code).toBe("CONFIG_INVALID");
    expect(error.message).toContain("timezone");
    expect(error.message).toContain(range);
    expect(error.details).toMatchObject({ dbCode: 1298, sqlState: "HY000", retryable: false });
    expect(error.details.dbMessage).toBeUndefined();
  });

  test("the breaker treats it as permanent: no endless retries", () => {
    expect(isPermanentFailure(refusedTimeZone(serverError, "mariadb"))).toBe(true);
  });
});
