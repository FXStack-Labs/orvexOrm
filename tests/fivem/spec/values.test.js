// tests/fivem/spec/values.test.js
// Pure helpers of the spike S1 bridge resource (orvex-spike).
// Run: bun test tests/fivem/spec
const { describe, expect, test } = require("bun:test");
const Values = require("../spike-bridge/values.js");

describe("describeJs", () => {
  test("reports absent values", () => {
    expect(Values.describeJs(undefined)).toBe("undefined");
    expect(Values.describeJs(null)).toBe("null");
  });

  test("reports special numbers", () => {
    expect(Values.describeJs(-0)).toBe("number -0");
    expect(Values.describeJs(Number.NaN)).toBe("number NaN");
    expect(Values.describeJs(Number.POSITIVE_INFINITY)).toBe("number Infinity");
    expect(Values.describeJs(42)).toBe("number 42 (safe int)");
    expect(Values.describeJs(2 ** 53 + 2)).toBe("number 9007199254740994 (unsafe int)");
    expect(Values.describeJs(1.5)).toBe("number 1.5");
  });

  test("reports bigint, buffer and date", () => {
    expect(Values.describeJs(10n)).toBe("bigint 10n");
    expect(Values.describeJs(Buffer.from([0, 255]))).toBe("Buffer(2) 00ff");
    expect(Values.describeJs(new Uint8Array([1]))).toBe("Uint8Array(1) 01");
    expect(Values.describeJs(new Date(0))).toBe("Date 1970-01-01T00:00:00.000Z");
  });

  test("reports strings with their UTF-8 bytes", () => {
    expect(Values.describeJs("ab")).toBe('string "ab" utf8=6162');
    expect(Values.describeJs("�")).toBe('string "�" utf8=efbfbd');
  });

  test("reports arrays with holes and objects", () => {
    // biome-ignore lint/suspicious/noSparseArray: the hole is the case under test
    expect(Values.describeJs([1, , 3])).toBe("Array(3) [number 1 (safe int), <hole>, number 3 (safe int)]");
    expect(Values.describeJs({})).toBe("Object {}");
    expect(Values.describeJs({ a: true })).toBe("Object {a: boolean true}");
    expect(Values.describeJs({ a: { b: { c: 1 } } })).toBe("Object {a: Object {b: Object {…}}}");
  });
});

describe("makeValue", () => {
  test("builds the JS-only values", () => {
    expect(Values.makeValue("date")).toBeInstanceOf(Date);
    expect(typeof Values.makeValue("bigint")).toBe("bigint");
    expect(Buffer.isBuffer(Values.makeValue("buffer"))).toBe(true);
    expect(Values.makeValue("undefined")).toBeUndefined();
  });

  test("lists every kind", () => {
    for (const kind of Values.KINDS) expect(() => Values.makeValue(kind)).not.toThrow();
  });

  test("rejects an unknown kind", () => {
    expect(() => Values.makeValue("nope")).toThrow(RangeError);
  });
});

describe("makeRows", () => {
  test("builds n rows of a typical shape", () => {
    const rows = Values.makeRows(3);
    expect(rows).toHaveLength(3);
    expect(Object.keys(rows[0]).sort()).toEqual(
      ["active", "createdAt", "id", "identifier", "money", "name", "note"].sort(),
    );
    expect(rows[2].id).toBe(3);
  });

  test("rejects an invalid count", () => {
    expect(() => Values.makeRows(-1)).toThrow(RangeError);
    expect(() => Values.makeRows(1.5)).toThrow(RangeError);
    expect(() => Values.makeRows(Values.MAX_ROWS + 1)).toThrow(RangeError);
  });
});

describe("checkDelay", () => {
  test("accepts a bounded delay", () => {
    expect(Values.checkDelay(10000)).toBe(10000);
  });

  test("rejects an invalid delay", () => {
    expect(() => Values.checkDelay(-1)).toThrow(RangeError);
    expect(() => Values.checkDelay("10")).toThrow(RangeError);
    expect(() => Values.checkDelay(Values.MAX_DELAY_MS + 1)).toThrow(RangeError);
  });
});
