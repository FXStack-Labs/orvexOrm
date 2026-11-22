// driver/tests/unit/mysql/session-time-zone.test.ts
// The session time_zone a MySQL / MariaDB connection sets at opening (ADR 0007, A-14).

import { describe, expect, test } from "bun:test";
import type { Timezone } from "../../../src/config/option-values";
import { sessionTimeZone } from "../../../src/mysql/connection";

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
