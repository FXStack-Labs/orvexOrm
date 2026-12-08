// driver/tests/unit/mysql/binds.test.ts
// COM_STMT_EXECUTE payload and bind types (plan §3.2).

import { describe, expect, test } from "bun:test";
import { encodeExecute } from "../../../src/mysql/binds";
import { COLUMN_TYPE as T } from "../../../src/mysql/constants";

const UNSIGNED = 0x80;

/** Statement id 7, no cursor, one iteration. */
const HEAD = Buffer.from([0x17, 7, 0, 0, 0, 0x00, 1, 0, 0, 0]);

function int64(value: bigint): Buffer {
  const bytes = Buffer.alloc(8);
  bytes.writeBigInt64LE(value);
  return bytes;
}

describe("encodeExecute", () => {
  test("no parameter: header only", () => {
    expect(encodeExecute(7, [])).toEqual(HEAD);
  });

  test("every bind type, with the NULL bitmap and new-params-bound flag", () => {
    const double = Buffer.alloc(8);
    double.writeDoubleLE(1.5);
    const blob = Buffer.from([0, 255]);
    const payload = encodeExecute(7, [42, 1.5, true, "é", blob, null, 2n ** 63n, -(2n ** 63n)]);
    expect(payload).toEqual(
      Buffer.concat([
        HEAD,
        Buffer.from([0b0010_0000]),
        Buffer.from([1]),
        Buffer.from([T.LONGLONG, 0, T.DOUBLE, 0, T.TINY, 0, T.VAR_STRING, 0, T.BLOB, 0, T.NULL, 0]),
        Buffer.from([T.LONGLONG, UNSIGNED, T.LONGLONG, 0]),
        int64(42n),
        double,
        Buffer.from([1]),
        Buffer.from([2, 0xc3, 0xa9]),
        Buffer.from([2, 0, 255]),
        int64(-(2n ** 63n)),
        int64(-(2n ** 63n)),
      ]),
    );
  });

  test("a non-safe integer number is sent as DOUBLE, -0 as integer 0", () => {
    const payload = encodeExecute(7, [2 ** 60, -0]);
    expect(payload[HEAD.length + 2]).toBe(T.DOUBLE);
    expect(payload[HEAD.length + 4]).toBe(T.LONGLONG);
    expect(payload.subarray(-8)).toEqual(int64(0n));
  });

  test.each([Number.NaN, Number.POSITIVE_INFINITY, Number.NEGATIVE_INFINITY])("%p is PARAMS_INVALID", (value) => {
    expect(() => encodeExecute(1, ["a", value])).toThrow(
      expect.objectContaining({ code: "PARAMS_INVALID", details: { index: 2 } }),
    );
  });

  test.each([2n ** 64n, -(2n ** 63n) - 1n])("bigint %p out of 64 bits is PARAMS_INVALID", (value) => {
    expect(() => encodeExecute(1, [value])).toThrow(expect.objectContaining({ code: "PARAMS_INVALID" }));
  });

  test("the error message never contains the value", () => {
    let caught: unknown;
    try {
      encodeExecute(1, [2n ** 70n]);
    } catch (error) {
      caught = error;
    }
    expect(caught).toMatchObject({ code: "PARAMS_INVALID" });
    expect(String((caught as Error).message)).not.toContain(String(2n ** 70n));
  });
});
