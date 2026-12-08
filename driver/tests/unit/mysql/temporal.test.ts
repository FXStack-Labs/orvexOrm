// driver/tests/unit/mysql/temporal.test.ts
// Dates become milliseconds in the configured time zone (ADR 0007); TIME stays a string.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { formatTime, parseDateText, partsToMs } from "../../../src/mysql/temporal";

const previousTz = process.env.TZ;
beforeAll(() => {
  process.env.TZ = "Europe/Paris";
});
afterAll(() => {
  if (previousTz === undefined) delete process.env.TZ;
  else process.env.TZ = previousTz;
});

const NOON = { year: 2024, month: 7, day: 1, hour: 12, minute: 0, second: 0, microsecond: 0 };

describe("partsToMs", () => {
  test("local: the Node time zone (Paris, summer time)", () => {
    expect(partsToMs(NOON, "local")).toBe(Date.UTC(2024, 6, 1, 10));
  });

  test("utc and a fixed offset", () => {
    expect(partsToMs(NOON, "utc")).toBe(Date.UTC(2024, 6, 1, 12));
    expect(partsToMs(NOON, "+02:00")).toBe(Date.UTC(2024, 6, 1, 10));
    expect(partsToMs(NOON, "-05:30")).toBe(Date.UTC(2024, 6, 1, 17, 30));
  });

  test("microseconds are truncated to milliseconds", () => {
    expect(partsToMs({ ...NOON, microsecond: 123_999 }, "utc")).toBe(Date.UTC(2024, 6, 1, 12, 0, 0, 123));
  });

  test("years below 100 are not shifted to the 1900s", () => {
    expect(new Date(partsToMs({ ...NOON, year: 1 }, "utc") ?? 0).getUTCFullYear()).toBe(1);
    expect(new Date(partsToMs({ ...NOON, year: 1 }, "local") ?? 0).getFullYear()).toBe(1);
  });

  test("a zero date or zero month/day is null", () => {
    expect(partsToMs({ ...NOON, year: 0, month: 0, day: 0 }, "local")).toBeNull();
    expect(partsToMs({ ...NOON, day: 0 }, "utc")).toBeNull();
  });

  test("a local time skipped by the spring change moves forward, as JavaScript does", () => {
    const parts = { year: 2024, month: 3, day: 31, hour: 2, minute: 30, second: 0, microsecond: 0 };
    expect(partsToMs(parts, "local")).toBe(new Date(2024, 2, 31, 2, 30).getTime());
  });
});

describe("parseDateText", () => {
  test.each([
    ["2024-07-01", { ...NOON, hour: 0 }],
    ["2024-07-01 12:00:00", NOON],
    ["2024-07-01 12:00:00.5", { ...NOON, microsecond: 500_000 }],
    ["2024-07-01 12:00:00.000123", { ...NOON, microsecond: 123 }],
    ["0000-00-00 00:00:00", { year: 0, month: 0, day: 0, hour: 0, minute: 0, second: 0, microsecond: 0 }],
  ])("%s", (text, parts) => {
    expect(parseDateText(text)).toEqual(parts);
  });

  test("malformed text is a protocol error", () => {
    expect(() => parseDateText("yesterday")).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });
});

describe("formatTime", () => {
  test.each([
    [false, 0, 1, 2, 3, 0, 0, "01:02:03"],
    [true, 34, 22, 59, 59, 0, 0, "-838:59:59"],
    [false, 0, 0, 0, 1, 500_000, 3, "00:00:01.500"],
    [false, 0, 0, 0, 1, 7, 6, "00:00:01.000007"],
  ])("negative=%s days=%d → %s", (negative, days, hours, minutes, seconds, micro, decimals, text) => {
    expect(formatTime({ negative, days, hours, minutes, seconds, microsecond: micro }, decimals)).toBe(text);
  });
});
