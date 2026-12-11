// driver/tests/unit/postgres/values.test.ts
// Text-format values → the Lua-facing shapes of plan §3.4 (same as MySQL), the command
// tag → affectedRows.

import { describe, expect, test } from "bun:test";
import { affectedRowsOf } from "../../../src/postgres/command-tag";
import { OID } from "../../../src/postgres/constants";
import { decodeValue } from "../../../src/postgres/decode";
import { dateToMs, timestampToMs, timestamptzToMs } from "../../../src/postgres/temporal";

process.env.TZ = "Europe/Paris";

const UTC = { timezone: "utc" } as const;
const LOCAL = { timezone: "local" } as const;

function decode(oid: number, text: string | Buffer, settings: { timezone: "utc" | "local" } = UTC) {
  return decodeValue(oid, typeof text === "string" ? Buffer.from(text, "utf8") : text, settings);
}

describe("decodeValue", () => {
  test("int2, int4, oid → numbers", () => {
    expect(decode(OID.INT2, "-32768")).toBe(-32768);
    expect(decode(OID.INT4, "2147483647")).toBe(2147483647);
    expect(decode(OID.OID, "4294967295")).toBe(4294967295);
  });

  test("int8 → number up to 2^53 - 1, string beyond", () => {
    expect(decode(OID.INT8, "9007199254740991")).toBe(9007199254740991);
    expect(decode(OID.INT8, "9007199254740992")).toBe("9007199254740992");
    expect(decode(OID.INT8, "-9223372036854775808")).toBe("-9223372036854775808");
  });

  test("an integer text longer than any int8 is a PROTOCOL_ERROR, not a BigInt parse", () => {
    expect(decode(OID.INT8, "-0009223372036854775808")).toBe("-9223372036854775808");
    expect(() => decode(OID.INT8, "1".repeat(1_000_000))).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });

  test("bool → boolean", () => {
    expect(decode(OID.BOOL, "t")).toBe(true);
    expect(decode(OID.BOOL, "f")).toBe(false);
  });

  test.each(["x", "", "tx", "true", "F"])("bool %p is a PROTOCOL_ERROR", (text) => {
    expect(() => decode(OID.BOOL, text)).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });

  test("float4 / float8 → numbers, special values included", () => {
    expect(decode(OID.FLOAT4, "1.1")).toBe(1.1);
    expect(decode(OID.FLOAT8, "0.1")).toBe(0.1);
    expect(decode(OID.FLOAT8, "Infinity")).toBe(Number.POSITIVE_INFINITY);
    expect(decode(OID.FLOAT8, "-Infinity")).toBe(Number.NEGATIVE_INFINITY);
    expect(Number.isNaN(decode(OID.FLOAT8, "NaN") as number)).toBe(true);
  });

  test("numeric, time, interval, uuid, json, jsonb, text → strings", () => {
    expect(decode(OID.NUMERIC, "12345678901234567890.123")).toBe("12345678901234567890.123");
    expect(decode(OID.TIME, "13:45:00.5")).toBe("13:45:00.5");
    expect(decode(OID.INTERVAL, "1 day 02:00:00")).toBe("1 day 02:00:00");
    expect(decode(OID.UUID, "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11")).toBe("a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11");
    expect(decode(OID.JSONB, '{"a": 1}')).toBe('{"a": 1}');
    expect(decode(OID.JSON, '{"a":1}')).toBe('{"a":1}');
    expect(decode(OID.TEXT, "é€😀")).toBe("é€😀");
    expect(decode(99999, "{1,2}")).toBe("{1,2}");
  });

  test("invalid UTF-8 is replaced, never a lone surrogate", () => {
    expect(decode(OID.TEXT, Buffer.from([0x61, 0xff, 0x62]))).toBe(`a${String.fromCharCode(0xfffd)}b`);
  });

  test("bytea (hex output) → tagged base64", () => {
    expect(decode(OID.BYTEA, "\\x00ff80")).toEqual({ __orvex_b64: Buffer.from([0, 255, 128]).toString("base64") });
    expect(decode(OID.BYTEA, "\\x")).toEqual({ __orvex_b64: "" });
  });

  test("bytea (escape output) → tagged base64", () => {
    expect(decode(OID.BYTEA, "a\\000\\\\\\377")).toEqual({
      __orvex_b64: Buffer.from([0x61, 0, 0x5c, 0xff]).toString("base64"),
    });
  });

  test("dates and timestamps → milliseconds", () => {
    expect(decode(OID.DATE, "2024-03-31")).toBe(Date.UTC(2024, 2, 31));
    expect(decode(OID.TIMESTAMP, "2024-03-31 02:30:00", LOCAL)).toBe(new Date(2024, 2, 31, 2, 30).getTime());
    expect(decode(OID.TIMESTAMPTZ, "2024-03-31 02:30:00.25+02")).toBe(Date.UTC(2024, 2, 31, 0, 30, 0, 250));
  });
});

describe("temporal", () => {
  test("date: midnight in the configured time zone", () => {
    expect(dateToMs("2024-01-15", "utc")).toBe(Date.UTC(2024, 0, 15));
    expect(dateToMs("2024-01-15", "local")).toBe(new Date(2024, 0, 15).getTime());
    expect(dateToMs("2024-01-15", "+02:00")).toBe(Date.UTC(2024, 0, 14, 22));
  });

  test("timestamp: microseconds truncated to milliseconds", () => {
    expect(timestampToMs("2024-01-15 10:20:30.123987", "utc")).toBe(Date.UTC(2024, 0, 15, 10, 20, 30, 123));
  });

  test("timestamptz: hour, minute and second offsets", () => {
    expect(timestamptzToMs("2024-01-15 10:00:00+05:30")).toBe(Date.UTC(2024, 0, 15, 4, 30));
    expect(timestamptzToMs("2024-01-15 10:00:00-03")).toBe(Date.UTC(2024, 0, 15, 13));
    expect(timestamptzToMs("1900-01-01 00:00:00+00:09:21")).toBe(Date.UTC(1899, 11, 31, 23, 50, 39));
  });

  test("BC years and years beyond 9999", () => {
    expect(dateToMs("0001-01-01 BC", "utc")).toBe(new Date(Date.UTC(0, 0, 1)).setUTCFullYear(0));
    expect(timestampToMs("10000-01-01 00:00:00", "utc")).toBe(new Date(Date.UTC(2000, 0, 1)).setUTCFullYear(10000));
  });

  test("infinity stays a string", () => {
    expect(dateToMs("infinity", "utc")).toBe("infinity");
    expect(timestamptzToMs("-infinity")).toBe("-infinity");
  });

  test("the last instant JavaScript can hold is still milliseconds", () => {
    expect(dateToMs("275760-09-13", "utc")).toBe(8.64e15);
  });

  test.each([
    ["date", () => dateToMs("275761-01-01", "utc"), "275761-01-01"],
    ["date (local)", () => dateToMs("5874897-12-31", "local"), "5874897-12-31"],
    ["timestamp", () => timestampToMs("294276-12-31 23:59:59.999999", "+02:00"), "294276-12-31 23:59:59.999999"],
    ["timestamptz", () => timestamptzToMs("294276-12-31 23:59:59+00"), "294276-12-31 23:59:59+00"],
    [
      "timestamptz pushed past the end by its offset",
      () => timestamptzToMs("275760-09-13 00:00:00-01"),
      "275760-09-13 00:00:00-01",
    ],
  ])("beyond the JavaScript date range, %s stays the server text (like infinity)", (_name, run, text) => {
    expect(run()).toBe(text);
  });

  test("a malformed value is a PROTOCOL_ERROR", () => {
    expect(() => timestampToMs("yesterday", "utc")).toThrow("date");
  });
});

describe("affectedRowsOf", () => {
  test.each([
    ["INSERT 0 5", 5],
    ["UPDATE 3", 3],
    ["DELETE 0", 0],
    ["MERGE 2", 2],
    ["COPY 7", 7],
    ["SELECT 10", 0],
    ["CREATE TABLE", 0],
  ] as const)("%s → %d", (tag, rows) => {
    expect(affectedRowsOf(tag)).toBe(rows);
  });
});
