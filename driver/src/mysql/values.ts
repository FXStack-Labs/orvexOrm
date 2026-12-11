// driver/src/mysql/values.ts
// Values a decoded row may hold: only what crosses the FiveM bridge intact (S1 results).
// No BigInt, Date or Buffer: big integers become strings, dates milliseconds, binary data
// a tagged base64 string that database/driver.lua turns back into a Lua string.

import type { Timezone } from "../config/option-values";
import { protocolError } from "../transport/packet-reader";
import type { Column } from "./column";
import { BINARY_CHARSET, COLUMN_TYPE as T } from "./constants";

export type BinaryValue = { readonly __orvex_b64: string };
export type WireValue = string | number | boolean | BinaryValue;
/** NULL columns are left out: an absent key is nil on the Lua side. */
export type Row = Record<string, WireValue>;

export type DecodeSettings = { readonly timezone: Timezone };

const MIN_SAFE = BigInt(Number.MIN_SAFE_INTEGER);
const MAX_SAFE = BigInt(Number.MAX_SAFE_INTEGER);
/** BIT(n) holds at most 64 bits. */
const MAX_BIT_BYTES = 8;
/**
 * Longest integer text a server may send: MySQL ZEROFILL pads to the display width, at most
 * 255. Checked before BigInt, whose cost grows with the square of the length: a hostile
 * server must not stall the event loop FXServer shares.
 */
export const MAX_INTEGER_TEXT_LENGTH = 255;

/** 9 significant digits always read back as the same float32. */
const FLOAT32_MAX_DIGITS = 9;

export function binaryValue(bytes: Buffer): BinaryValue {
  return { __orvex_b64: bytes.toString("base64") };
}

/** A number when exact in a double (|v| ≤ 2^53 - 1), the decimal string otherwise. */
export function integerValue(value: bigint): number | string {
  return value >= MIN_SAFE && value <= MAX_SAFE ? Number(value) : value.toString();
}

/** TINYINT(1) and BIT(1) are booleans, as with oxmysql: in Lua, 0 would be true. */
export function isBooleanColumn(column: Column): boolean {
  return column.length === 1 && (column.type === T.TINY || column.type === T.BIT);
}

/** Binary collation on a string type: BLOB, BINARY, VARBINARY, GEOMETRY. JSON is always text. */
function isBinaryColumn(column: Column): boolean {
  return column.charset === BINARY_CHARSET && column.type !== T.JSON;
}

/** Text as UTF-8 (invalid sequences replaced, so no lone surrogate reaches the bridge). */
export function stringValue(bytes: Buffer, column: Column): string | BinaryValue {
  return isBinaryColumn(column) ? binaryValue(bytes) : bytes.toString("utf8");
}

/** BIT(n): big-endian bytes; BIT(1) a boolean. */
export function bitValue(bytes: Buffer, column: Column): boolean | number | string {
  if (bytes.length > MAX_BIT_BYTES) throw protocolError("BIT value wider than 64 bits");
  let value = 0n;
  for (const byte of bytes) value = (value << 8n) | BigInt(byte);
  return isBooleanColumn(column) ? value !== 0n : integerValue(value);
}

/** Shortest decimal that reads back as the same float32 (1.1f → 1.1, not 1.100000023841858). */
export function float32Value(value: number): number {
  if (!Number.isFinite(value)) return value;
  for (let digits = 1; digits <= FLOAT32_MAX_DIGITS; digits += 1) {
    const candidate = Number(value.toPrecision(digits));
    if (Math.fround(candidate) === value) return candidate;
  }
  return value;
}

/** Index of the last column of each name: with duplicates (a.id, b.id) the last one wins, as in mysql2. */
function lastIndexByName(names: readonly string[]): ReadonlyMap<string, number> {
  return new Map(names.map((name, index) => [name, index] as const));
}

export type RowBuilder = (values: ReadonlyArray<WireValue | null>) => Row;

/**
 * Builds the object rows of one result: the column names are fixed for the result, so the
 * last index of each name is computed once instead of once per row. A column named
 * __proto__ stays an own property.
 */
export function rowBuilder(names: readonly string[]): RowBuilder {
  const last = lastIndexByName(names);
  return (values) => {
    const row: Row = {};
    values.forEach((value, index) => {
      const name = names[index] as string;
      if (value === null || last.get(name) !== index) return;
      if (name !== "__proto__") {
        row[name] = value;
        return;
      }
      Object.defineProperty(row, name, { value, enumerable: true, writable: true, configurable: true });
    });
    return row;
  };
}

/** One object row (see rowBuilder, which reading a whole result uses). */
export function toRow(names: readonly string[], values: ReadonlyArray<WireValue | null>): Row {
  return rowBuilder(names)(values);
}
