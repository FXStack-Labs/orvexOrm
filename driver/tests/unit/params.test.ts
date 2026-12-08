// driver/tests/unit/params.test.ts

import { describe, expect, test } from "bun:test";
import { MAX_PARAMS, readParams } from "../../src/fivem/params";
import { DriverError } from "../../src/protocol/envelope";

function paramsErrorOf(action: () => unknown): DriverError {
  try {
    action();
  } catch (error) {
    if (error instanceof DriverError) return error;
    throw error;
  }
  throw new Error("expected a DriverError");
}

// paramAt is module-private: readParams validates the whole table against n first,
// so every read path rejects keys outside 1..n.
describe("readParams: reading values", () => {
  test("reads a Lua sequence received as an array", () => {
    expect(readParams(["a", 2, true], 3)).toEqual(["a", 2, true]);
  });

  test("reads a Lua table received as a 1-indexed map", () => {
    expect(readParams({ "1": "a", "2": 2 }, 2)).toEqual(["a", 2]);
  });

  test("returns null for a hole, in an array or in a map", () => {
    expect(readParams(["a", undefined, "c"], 3)[1]).toBeNull();
    expect(readParams(["a", null, "c"], 3)[1]).toBeNull();
    expect(readParams({ "1": "a", "3": "c" }, 3)[1]).toBeNull();
  });

  test("returns null past the end of the table (trailing nil lost by msgpack)", () => {
    expect(readParams(["a"], 4)[3]).toBeNull();
    expect(readParams(null, 1)).toEqual([null]);
    expect(readParams(undefined, 1)).toEqual([null]);
  });

  test("keeps every bindable scalar", () => {
    const buffer = Buffer.from([1, 2, 3]);
    const raw = ["s", 1.5, 10n, false, null, buffer];
    expect(readParams(raw, raw.length)).toEqual(["s", 1.5, 10n, false, null, buffer]);
  });

  test("rejects a nested table with PARAMS_INVALID and its 1-based position", () => {
    const error = paramsErrorOf(() => readParams(["a", { x: 1 }], 2));
    expect(error.code).toBe("PARAMS_INVALID");
    expect(error.details).toEqual({ index: 2 });
  });

  test("rejects a nested array with PARAMS_INVALID", () => {
    expect(paramsErrorOf(() => readParams([[1, 2]], 1)).code).toBe("PARAMS_INVALID");
  });

  test("rejects a value msgpack cannot bind (function)", () => {
    expect(paramsErrorOf(() => readParams([() => 1], 1)).code).toBe("PARAMS_INVALID");
  });

  test("rejects params that are not a table when n > 0", () => {
    expect(paramsErrorOf(() => readParams("a", 1)).code).toBe("PARAMS_INVALID");
    expect(paramsErrorOf(() => readParams(42, 1)).code).toBe("PARAMS_INVALID");
  });

  test("with n = 0 the params are never read: even a value that is not a table gives none", () => {
    // Characterization: nothing is bound, and the Lua facade refuses such params first.
    // Refusing them here too would change what the export accepts (open point).
    expect(readParams("a", 0)).toEqual([]);
    expect(readParams(42, 0)).toEqual([]);
  });
});

describe("readParams", () => {
  test("reads n values from an array, filling holes and the tail with null", () => {
    expect(readParams(["a", undefined], 3)).toEqual(["a", null, null]);
  });

  test("reads n values from a 1-indexed map with holes", () => {
    expect(readParams({ "1": "a", "3": "c" }, 3)).toEqual(["a", null, "c"]);
  });

  test("accepts no params when n is 0", () => {
    expect(readParams(undefined, 0)).toEqual([]);
    expect(readParams(null, 0)).toEqual([]);
    expect(readParams([], 0)).toEqual([]);
    expect(readParams({}, 0)).toEqual([]);
  });

  test("rejects an array longer than n", () => {
    const error = paramsErrorOf(() => readParams(["a", "b"], 1));
    expect(error.code).toBe("PARAMS_INVALID");
    expect(error.message).toContain("1");
  });

  test("rejects map keys outside 1..n", () => {
    expect(paramsErrorOf(() => readParams({ "0": "a" }, 1)).code).toBe("PARAMS_INVALID");
    expect(paramsErrorOf(() => readParams({ "1": "a", "3": "c" }, 2)).code).toBe("PARAMS_INVALID");
  });

  test("rejects map keys that are not canonical positive integers", () => {
    expect(paramsErrorOf(() => readParams({ name: "a" }, 1)).code).toBe("PARAMS_INVALID");
    expect(paramsErrorOf(() => readParams({ "01": "a" }, 1)).code).toBe("PARAMS_INVALID");
    expect(paramsErrorOf(() => readParams({ "1.5": "a" }, 2)).code).toBe("PARAMS_INVALID");
  });

  test("rejects a nested table anywhere in the params", () => {
    expect(paramsErrorOf(() => readParams({ "2": { x: 1 } }, 2)).code).toBe("PARAMS_INVALID");
  });

  test("rejects an invalid n", () => {
    expect(paramsErrorOf(() => readParams([], -1)).code).toBe("PARAMS_INVALID");
    expect(paramsErrorOf(() => readParams([], 1.5)).code).toBe("PARAMS_INVALID");
    expect(paramsErrorOf(() => readParams([], Number.NaN)).code).toBe("PARAMS_INVALID");
  });

  test("accepts n up to MAX_PARAMS, the MySQL placeholder limit", () => {
    expect(MAX_PARAMS).toBe(65535);
    expect(readParams([], MAX_PARAMS)).toHaveLength(MAX_PARAMS);
  });

  test("rejects n above MAX_PARAMS before allocating anything", () => {
    expect(paramsErrorOf(() => readParams([], MAX_PARAMS + 1)).code).toBe("PARAMS_INVALID");
    expect(paramsErrorOf(() => readParams([], 2 ** 32)).code).toBe("PARAMS_INVALID");
    expect(paramsErrorOf(() => readParams([], Number.POSITIVE_INFINITY)).code).toBe("PARAMS_INVALID");
  });

  test("never echoes a param value in the error message", () => {
    const error = paramsErrorOf(() => readParams(["secret-value", "other"], 1));
    expect(error.message).not.toContain("secret-value");
  });
});

describe("readParams: binary marker (S1: raw bytes do not survive the bridge)", () => {
  test("{ __orvex_b64 } becomes the decoded Buffer", () => {
    const [value] = readParams([{ __orvex_b64: Buffer.from([0, 255, 128]).toString("base64") }], 1);
    expect(Buffer.isBuffer(value)).toBe(true);
    expect([...(value as Buffer)]).toEqual([0, 255, 128]);
  });

  test("an empty marker is an empty Buffer", () => {
    expect(readParams([{ __orvex_b64: "" }], 1)).toEqual([Buffer.alloc(0)]);
  });

  test.each([
    [{ __orvex_b64: "not base64!" }, "invalid characters"],
    [{ __orvex_b64: 12 }, "not a string"],
    [{ __orvex_b64: "AA==", extra: 1 }, "extra keys"],
  ])("refuses %p (%s) with PARAMS_INVALID", (marker) => {
    expect(() => readParams([marker], 1)).toThrow(expect.objectContaining({ code: "PARAMS_INVALID" }));
  });
});
