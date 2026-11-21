// tests/fivem/spike-bridge/values.js
// Pure helpers of the spike S1 bridge resource (orvex-spike): describe a JS value
// exactly as received, build the JS-only values of the matrix and the big result set.
// FiveM loads it as a server_script (global OrvexSpikeValues); the specs load it with require().

const MAX_ROWS = 200_000;
const MAX_DELAY_MS = 60_000;
const MAX_ITEMS = 5;
const MAX_DEPTH = 2;
const MAX_HEX_BYTES = 32;

const FACTORIES = {
  date: () => new Date(Date.UTC(2026, 10, 21, 12, 34, 56, 789)),
  bigint: () => 10n,
  bigintHuge: () => 2n ** 63n - 1n,
  buffer: () => Buffer.from([0, 255, 0x80]),
  uint8array: () => new Uint8Array([1, 2]),
  undefined: () => undefined,
  null: () => null,
  arrayWithUndefined: () => [1, undefined, 3],
  arrayWithNull: () => [1, null, 3],
  // biome-ignore lint/suspicious/noSparseArray: the hole is the case under test
  sparseArray: () => [1, , 3],
  objectWithUndefined: () => ({ a: 1, b: undefined }),
  negativeZero: () => -0,
  nan: () => Number.NaN,
  infinity: () => Number.POSITIVE_INFINITY,
  unsafeInteger: () => 2 ** 53 + 2,
  float: () => 0.1,
  integerFloat: () => 1.0,
  loneSurrogate: () => "\uD800",
  map: () => new Map([[1, "a"]]),
  emptyArray: () => [],
  emptyObject: () => ({}),
};

const KINDS = Object.freeze(Object.keys(FACTORIES));

/** @param {Uint8Array} bytes @returns {string} */
function toHex(bytes) {
  const hex = Buffer.from(bytes.subarray(0, MAX_HEX_BYTES)).toString("hex");
  return bytes.length > MAX_HEX_BYTES ? `${hex}…` : hex;
}

/** @param {number} value @returns {string} */
function describeNumber(value) {
  if (Object.is(value, -0)) return "number -0";
  if (!Number.isInteger(value)) return `number ${value}`;
  const safety = Number.isSafeInteger(value) ? "safe int" : "unsafe int";
  return `number ${value} (${safety})`;
}

/** @param {string} value @returns {string} */
function describeString(value) {
  return `string ${JSON.stringify(value)} utf8=${toHex(Buffer.from(value, "utf8"))}`;
}

/** @param {unknown[]} value @param {number} depth @returns {string} */
function describeArray(value, depth) {
  const shown = [];
  for (let index = 0; index < Math.min(value.length, MAX_ITEMS); index++) {
    shown.push(index in value ? describeAt(value[index], depth + 1) : "<hole>");
  }
  if (value.length > MAX_ITEMS) shown.push("…");
  return `Array(${value.length}) [${shown.join(", ")}]`;
}

/** @param {object} value @param {number} depth @returns {string} */
function describeObject(value, depth) {
  const keys = Object.keys(value);
  if (keys.length > 0 && depth >= MAX_DEPTH) return "Object {…}";
  const shown = keys.slice(0, MAX_ITEMS).map((key) => `${key}: ${describeAt(value[key], depth + 1)}`);
  if (keys.length > MAX_ITEMS) shown.push(`… (${keys.length} keys)`);
  return `Object {${shown.join(", ")}}`;
}

/** @param {object} value @param {number} depth @returns {string} */
function describeInstance(value, depth) {
  if (Buffer.isBuffer(value)) return `Buffer(${value.length}) ${toHex(value)}`;
  if (value instanceof Uint8Array) return `Uint8Array(${value.length}) ${toHex(value)}`;
  if (value instanceof Date) return `Date ${value.toISOString()}`;
  if (value instanceof Map) return `Map(${value.size})`;
  if (Array.isArray(value)) return describeArray(value, depth);
  return describeObject(value, depth);
}

/** @param {unknown} value @param {number} depth @returns {string} */
function describeAt(value, depth) {
  if (value === null) return "null";
  switch (typeof value) {
    case "undefined":
      return "undefined";
    case "number":
      return describeNumber(value);
    case "bigint":
      return `bigint ${value}n`;
    case "string":
      return describeString(value);
    case "object":
      return describeInstance(value, depth);
    default:
      return `${typeof value} ${String(value)}`;
  }
}

/**
 * Exact, readable description of a value as seen by JS after the bridge.
 * @param {unknown} value
 * @returns {string}
 */
function describeJs(value) {
  return describeAt(value, 0);
}

/**
 * Builds one JS-only value of the matrix.
 * @param {string} kind one of KINDS
 * @returns {unknown}
 */
function makeValue(kind) {
  if (!Object.hasOwn(FACTORIES, kind)) throw new RangeError(`unknown kind: ${String(kind)}`);
  return FACTORIES[kind]();
}

/**
 * n rows shaped like a typical players table.
 * @param {number} count integer in 0..MAX_ROWS
 * @returns {Array<{id: number, identifier: string, name: string, money: number, active: boolean, createdAt: number, note: null}>}
 */
function makeRows(count) {
  if (!Number.isInteger(count) || count < 0 || count > MAX_ROWS) {
    throw new RangeError(`row count must be an integer in 0..${MAX_ROWS}`);
  }
  const createdAt = Date.UTC(2026, 0, 1);
  return Array.from({ length: count }, (_, index) => ({
    id: index + 1,
    identifier: `license:${(index + 1).toString(16).padStart(40, "0")}`,
    name: `Player ${index + 1}`,
    money: (index * 137) % 100_000,
    active: index % 2 === 0,
    createdAt: createdAt + index * 1000,
    note: null,
  }));
}

/**
 * @param {unknown} ms
 * @returns {number} the delay, when it is an integer in 0..MAX_DELAY_MS
 */
function checkDelay(ms) {
  if (!Number.isInteger(ms) || ms < 0 || ms > MAX_DELAY_MS) {
    throw new RangeError(`delay must be an integer in 0..${MAX_DELAY_MS} ms`);
  }
  return ms;
}

const OrvexSpikeValues = Object.freeze({
  KINDS,
  MAX_ROWS,
  MAX_DELAY_MS,
  describeJs,
  makeValue,
  makeRows,
  checkDelay,
});

globalThis.OrvexSpikeValues = OrvexSpikeValues;
if (typeof module !== "undefined" && module.exports) module.exports = OrvexSpikeValues;
