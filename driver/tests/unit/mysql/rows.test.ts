// driver/tests/unit/mysql/rows.test.ts
// Column definitions and the text and binary row decoders (plan §3.4).

import { describe, expect, test } from "bun:test";
import { decodeBinaryRow } from "../../../src/mysql/binary-row";
import { parseColumn } from "../../../src/mysql/column";
import { COLUMN_FLAG, COLUMN_TYPE as T } from "../../../src/mysql/constants";
import { decodeTextRow } from "../../../src/mysql/text-row";
import { type DecodeSettings, float32Value, rowBuilder, toRow } from "../../../src/mysql/values";
import { BINARY, binaryRow, type ColumnSpec, columnDef, lenenc, textRow } from "../../support/mysql-results";

const UTC: DecodeSettings = { timezone: "utc" };

function columns(...specs: ColumnSpec[]) {
  return specs.map((spec) => parseColumn(columnDef(spec)));
}

function i64(value: bigint): Buffer {
  const bytes = Buffer.alloc(8);
  bytes.writeBigInt64LE(value);
  return bytes;
}

function u64(value: bigint): Buffer {
  const bytes = Buffer.alloc(8);
  bytes.writeBigUInt64LE(value);
  return bytes;
}

describe("parseColumn", () => {
  test("reads name, type, flags, charset, length and decimals", () => {
    const spec = { name: "émoji", type: T.LONGLONG, flags: COLUMN_FLAG.UNSIGNED, length: 20, decimals: 0 };
    expect(parseColumn(columnDef(spec))).toEqual({ ...spec, charset: BINARY });
  });

  test("a truncated definition is a protocol error", () => {
    expect(() => parseColumn(columnDef({ name: "x", type: T.LONG }).subarray(0, 20))).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });
});

describe("decodeTextRow", () => {
  test("integers, booleans, floats, decimals and NULL", () => {
    const cols = columns(
      { name: "i", type: T.LONG },
      { name: "flag", type: T.TINY, length: 1 },
      { name: "off", type: T.TINY, length: 1 },
      { name: "d", type: T.DOUBLE },
      { name: "dec", type: T.NEWDECIMAL },
      { name: "n", type: T.LONG },
      { name: "y", type: T.YEAR },
    );
    const row = textRow(["-42", "1", "0", "1.5", "12345678901234567890.12", null, "2024"]);
    expect(decodeTextRow(row, cols, UTC)).toEqual([-42, true, false, 1.5, "12345678901234567890.12", null, 2024]);
  });

  test("BIGINT is a number up to 2^53 - 1, a string beyond", () => {
    const cols = columns(
      { name: "a", type: T.LONGLONG },
      { name: "b", type: T.LONGLONG },
      { name: "c", type: T.LONGLONG },
    );
    const row = textRow(["9007199254740991", "9007199254740993", "-9223372036854775808"]);
    expect(decodeTextRow(row, cols, UTC)).toEqual([9007199254740991, "9007199254740993", "-9223372036854775808"]);
  });

  test("dates in milliseconds, zero date as NULL, TIME as text", () => {
    const cols = columns(
      { name: "dt", type: T.DATETIME },
      { name: "d", type: T.DATE },
      { name: "zero", type: T.TIMESTAMP },
      { name: "t", type: T.TIME },
    );
    const row = textRow(["2024-07-01 12:00:00.250", "2024-07-01", "0000-00-00 00:00:00", "-12:30:00"]);
    expect(decodeTextRow(row, cols, UTC)).toEqual([
      Date.UTC(2024, 6, 1, 12, 0, 0, 250),
      Date.UTC(2024, 6, 1),
      null,
      "-12:30:00",
    ]);
  });

  test("text as UTF-8, binary charset as tagged base64, JSON as text", () => {
    const cols = columns(
      { name: "s", type: T.VAR_STRING },
      { name: "b", type: T.BLOB, charset: BINARY },
      { name: "j", type: T.JSON, charset: BINARY },
      { name: "e", type: T.STRING, flags: COLUMN_FLAG.ENUM },
    );
    const bytes = Buffer.from([0x00, 0xff, 0x80]);
    const row = textRow(["héllo 😀", bytes, '{"a":1}', "red"]);
    expect(decodeTextRow(row, cols, UTC)).toEqual([
      "héllo 😀",
      { __orvex_b64: bytes.toString("base64") },
      '{"a":1}',
      "red",
    ]);
  });

  test("invalid UTF-8 in a text column is replaced, never passed through", () => {
    const cols = columns({ name: "s", type: T.VAR_STRING });
    expect(decodeTextRow(textRow([Buffer.from([0x61, 0xff])]), cols, UTC)).toEqual(["a�"]);
  });

  test("BIT(1) is a boolean, wider BIT a number", () => {
    const cols = columns({ name: "b1", type: T.BIT, length: 1 }, { name: "b9", type: T.BIT, length: 9 });
    expect(decodeTextRow(textRow([Buffer.from([1]), Buffer.from([1, 2])]), cols, UTC)).toEqual([true, 258]);
  });

  test("a BIT value wider than 8 bytes is a protocol error, not a BigInt fold", () => {
    const cols = columns({ name: "b", type: T.BIT, length: 64 });
    expect(decodeTextRow(textRow([Buffer.alloc(8, 0xff)]), cols, UTC)).toEqual(["18446744073709551615"]);
    expect(() => decodeTextRow(textRow([Buffer.alloc(9)]), cols, UTC)).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });

  test("a LONGLONG text longer than any display width is a protocol error", () => {
    const cols = columns({ name: "l", type: T.LONGLONG });
    const zerofill = `${"0".repeat(254)}7`;
    expect(decodeTextRow(textRow([zerofill]), cols, UTC)).toEqual([7]);
    expect(() => decodeTextRow(textRow([`${"0".repeat(255)}7`]), cols, UTC)).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });

  test("a row with fewer values than columns is a protocol error", () => {
    const cols = columns({ name: "a", type: T.LONG }, { name: "b", type: T.LONG });
    expect(() => decodeTextRow(textRow(["1"]), cols, UTC)).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });
});

describe("decodeBinaryRow", () => {
  test("signed and unsigned integers by width", () => {
    const cols = columns(
      { name: "t", type: T.TINY },
      { name: "tu", type: T.TINY, flags: COLUMN_FLAG.UNSIGNED },
      { name: "s", type: T.SHORT },
      { name: "l", type: T.LONG },
      { name: "lu", type: T.LONG, flags: COLUMN_FLAG.UNSIGNED },
      { name: "i24", type: T.INT24 },
      { name: "y", type: T.YEAR },
    );
    const row = binaryRow([
      Buffer.from([0xff]),
      Buffer.from([0xff]),
      Buffer.from([0xfe, 0xff]),
      Buffer.from([0xff, 0xff, 0xff, 0xff]),
      Buffer.from([0xff, 0xff, 0xff, 0xff]),
      Buffer.from([0x00, 0x00, 0x80, 0xff]),
      Buffer.from([0xe8, 0x07]),
    ]);
    expect(decodeBinaryRow(row, cols, UTC)).toEqual([-1, 255, -2, -1, 4294967295, -8388608, 2024]);
  });

  test("BIGINT signed and unsigned around 2^53 and 2^64", () => {
    const cols = columns(
      { name: "a", type: T.LONGLONG },
      { name: "b", type: T.LONGLONG },
      { name: "c", type: T.LONGLONG, flags: COLUMN_FLAG.UNSIGNED },
      { name: "d", type: T.LONGLONG },
    );
    const row = binaryRow([i64(2n ** 53n - 1n), i64(2n ** 53n + 1n), u64(2n ** 64n - 1n), i64(-(2n ** 63n))]);
    expect(decodeBinaryRow(row, cols, UTC)).toEqual([
      9007199254740991,
      "9007199254740993",
      "18446744073709551615",
      "-9223372036854775808",
    ]);
  });

  test("TINYINT(1) is a boolean and 0 is false", () => {
    const cols = columns({ name: "on", type: T.TINY, length: 1 }, { name: "off", type: T.TINY, length: 1 });
    expect(decodeBinaryRow(binaryRow([Buffer.from([1]), Buffer.from([0])]), cols, UTC)).toEqual([true, false]);
  });

  test("FLOAT as its shortest float32 decimal, DOUBLE exact", () => {
    const cols = columns({ name: "f", type: T.FLOAT }, { name: "d", type: T.DOUBLE });
    const f = Buffer.alloc(4);
    f.writeFloatLE(123456.7);
    const d = Buffer.alloc(8);
    d.writeDoubleLE(0.1);
    expect(decodeBinaryRow(binaryRow([f, d]), cols, UTC)).toEqual([123456.7, 0.1]);
  });

  test("FLOAT that needs 9 significant digits to read back", () => {
    const value = Math.fround(10.0000105);
    expect(float32Value(value)).toBe(10.0000105);
    expect(Math.fround(float32Value(value))).toBe(value);
  });

  test("dates of every encoded length, and TIME", () => {
    const cols = columns(
      { name: "zero", type: T.DATETIME },
      { name: "d", type: T.DATE },
      { name: "dt", type: T.DATETIME },
      { name: "dtm", type: T.TIMESTAMP, decimals: 6 },
      { name: "t", type: T.TIME },
      { name: "tm", type: T.TIME, decimals: 3 },
      { name: "t0", type: T.TIME },
      { name: "t0m", type: T.TIME, decimals: 3 },
    );
    const date = Buffer.from([4, 0xe8, 0x07, 7, 1]);
    const dateTime = Buffer.from([7, 0xe8, 0x07, 7, 1, 12, 30, 15]);
    const micro = Buffer.alloc(4);
    micro.writeUInt32LE(250_000);
    const dateTimeMicro = Buffer.concat([Buffer.from([11, 0xe8, 0x07, 7, 1, 12, 30, 15]), micro]);
    const days = Buffer.alloc(4);
    days.writeUInt32LE(1);
    const time = Buffer.concat([Buffer.from([8, 1]), days, Buffer.from([2, 3, 4])]);
    const timeMicro = Buffer.concat([Buffer.from([12, 0]), Buffer.alloc(4), Buffer.from([0, 0, 1]), micro]);
    const row = binaryRow([
      Buffer.from([0]),
      date,
      dateTime,
      dateTimeMicro,
      time,
      timeMicro,
      Buffer.from([0]),
      Buffer.from([0]),
    ]);
    expect(decodeBinaryRow(row, cols, UTC)).toEqual([
      null,
      Date.UTC(2024, 6, 1),
      Date.UTC(2024, 6, 1, 12, 30, 15),
      Date.UTC(2024, 6, 1, 12, 30, 15, 250),
      "-26:03:04",
      "00:00:01.250",
      "00:00:00",
      "00:00:00.000",
    ]);
  });

  test("NULL bitmap, strings, decimals and blobs", () => {
    const cols = columns(
      { name: "a", type: T.VAR_STRING },
      { name: "n", type: T.LONG },
      { name: "dec", type: T.NEWDECIMAL },
      { name: "b", type: T.BLOB, charset: BINARY },
    );
    const blob = Buffer.from(Array.from({ length: 256 }, (_, index) => index));
    const row = binaryRow([lenenc("x"), null, lenenc("-0.50"), lenenc(blob)]);
    expect(decodeBinaryRow(row, cols, UTC)).toEqual(["x", null, "-0.50", { __orvex_b64: blob.toString("base64") }]);
  });

  test("a value cut short is a protocol error", () => {
    const cols = columns({ name: "l", type: T.LONGLONG });
    expect(() => decodeBinaryRow(binaryRow([Buffer.from([1, 2])]), cols, UTC)).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });

  test("a date length outside 0, 4, 7 and 11 is a protocol error", () => {
    // 0xe8 0x07 = 2024; read as a 4-byte date, the fifth byte would become the next column.
    const cols = columns({ name: "d", type: T.DATETIME }, { name: "t", type: T.TINY });
    const row = binaryRow([Buffer.from([5, 0xe8, 0x07, 7, 1, 12])]);
    expect(() => decodeBinaryRow(row, cols, UTC)).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });

  test("a TIME length outside 0, 8 and 12 is a protocol error", () => {
    const cols = columns({ name: "t", type: T.TIME }, { name: "n", type: T.TINY });
    const row = binaryRow([Buffer.from([3, 0, 1, 0]), Buffer.from([0, 0, 0, 0, 0, 7])]);
    expect(() => decodeBinaryRow(row, cols, UTC)).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });

  test("a BIT value wider than 8 bytes is a protocol error", () => {
    const cols = columns({ name: "b", type: T.BIT, length: 64 });
    expect(() => decodeBinaryRow(binaryRow([lenenc(Buffer.alloc(9))]), cols, UTC)).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });

  test("bytes left after the last value are a protocol error", () => {
    const cols = columns({ name: "t", type: T.TINY });
    expect(() => decodeBinaryRow(binaryRow([Buffer.from([1, 2])]), cols, UTC)).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });
});

describe("toRow", () => {
  test("duplicate column names: the last one wins, even when it is NULL (as mysql2)", () => {
    expect(toRow(["id", "id"], [1, null])).toEqual({});
    expect(toRow(["id", "id"], [null, 2])).toEqual({ id: 2 });
    expect(toRow(["id", "name", "id"], [1, "a", 3])).toEqual({ id: 3, name: "a" });
  });

  test("a duplicate __proto__ column follows the same rule", () => {
    const row = toRow(["__proto__", "__proto__"], ["x", null]);
    expect(Object.keys(row)).toEqual([]);
    expect(Object.getPrototypeOf(row)).toBe(Object.prototype);
  });

  test("rowBuilder: one builder per result applies the same rule to every row", () => {
    const build = rowBuilder(["id", "name", "id", "__proto__"]);
    expect(build([1, "a", 3, null])).toEqual({ id: 3, name: "a" });
    expect(build([1, "b", null, "x"])).toEqual({ name: "b", ["__proto__"]: "x" });
    const third = build([null, null, 5, "y"]);
    expect(third).toEqual({ id: 5, ["__proto__"]: "y" });
    expect(Object.getPrototypeOf(third)).toBe(Object.prototype);
  });
});
